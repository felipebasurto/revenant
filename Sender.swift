// Open Mac Revive sender. Runs on the MacBook: finds the old Mac, adds a virtual display (or copies the main one)
// and streams it there.
// All mutable state is confined to `queue`.
import AppKit
import Network
import ScreenCaptureKit
import VideoToolbox

let framesPerSecond: Int32 = 60
let maxInFlight = 3          // frames sent but not yet decoded; more would only add delay
let maxBitrate = 16_000_000   // more looks the same here and adds delay
let minBitrate = 6_000_000
// Deprecated and hidden from Swift, but still the only way to know that another app hid the cursor.
private typealias CursorVisible = @convention(c) () -> Int32
private let cursorVisible: CursorVisible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible")
    .map { unsafeBitCast($0, to: CursorVisible.self) }

enum PictureSize: String, CaseIterable {
    case sharp, medium, large
    /// Picture size for a panel of this many pixels. Panels wider than 2560 get exactly half: sharp at 2x,
    /// and their H.264 decoders stop before 5K.
    func pixels(for panel: CGSize) -> (width: Int, height: Int) {
        let base = (panel.width > 2560 ? 0.5 : 1) * (self == .sharp ? 1 : self == .medium ? 0.8 : 0.75)
        return (Int(panel.width * base) & ~1, Int(panel.height * base) & ~1)
    }
    var name: String { self == .sharp ? "Nítida" : self == .medium ? "Intermedia" : "Letra grande" }
}

/// Where the iMac stands next to the MacBook; `asIs` leaves the macOS arrangement alone.
enum Side: String, CaseIterable {
    case asIs, left, above, right
    var name: String { ["asIs": "Sin tocar", "left": "Izquierda", "above": "Arriba", "right": "Derecha"][rawValue]! }
}

enum Preferences {
    static var size: PictureSize {
        get { PictureSize(rawValue: UserDefaults.standard.string(forKey: "size") ?? "") ?? .sharp }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "size") }
    }
    static var side: Side {
        get { Side(rawValue: UserDefaults.standard.string(forKey: "side") ?? "") ?? .asIs }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "side") }
    }
    static var mirror: Bool {
        get { UserDefaults.standard.bool(forKey: "mirror") }
        set { UserDefaults.standard.set(newValue, forKey: "mirror") }
    }
    /// Which discovered Mac to use; empty takes the first one found.
    static var receiver: String {
        get { UserDefaults.standard.string(forKey: "receiver") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "receiver") }
    }
    /// Typed address, for networks where discovery does not get through; empty means discover.
    static var host: String {
        get { UserDefaults.standard.string(forKey: "address") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "address") }
    }
}

enum LinkState: Equatable {
    case searching, connected
    case paused(String)
    case problem(String)
}

/// Medians over the last two seconds, in milliseconds.
struct LinkStats {
    var picture: Double?
    var pointer: Double?
}

final class Engine: NSObject, SCStreamOutput, SCStreamDelegate {
    var onState: ((LinkState) -> Void)?     // called on the main thread
    var onStats: ((LinkStats) -> Void)?     // called on the main thread
    var onFound: (([String]) -> Void)?      // called on the main thread: old Macs seen on the network
    var onPanel: ((CGSize) -> Void)?        // called on the main thread

    private let queue = DispatchQueue(label: "sender", qos: .userInteractive)
    private var enabled = true
    private var connection: NWConnection?
    private var connected = false
    /// What is being streamed: a virtual display of our own, or the main display when copying it.
    private struct Source {
        let id: CGDirectDisplayID
        let virtual: CGVirtualDisplay?
        let width: Int
        let height: Int
    }
    private var source: Source?
    private var panel = CGSize(width: 2560, height: 1440)   // the old Mac says its own on connecting
    private var browser: NWBrowser?
    private var found: [String: NWEndpoint] = [:]
    private var teardown: DispatchWorkItem?
    private var stream: SCStream?
    private var encoder: VTCompressionSession?
    private var size = Preferences.size

    private var latest: CVImageBuffer?
    private var dirty = false            // `latest` has not been sent yet
    private var needsKeyframe = true
    private var sequence: UInt32 = 0
    private var inFlight: [UInt32: CFTimeInterval] = [:]
    private var pictureArrived = false   // the iMac has decoded a frame of this connection
    private var lastCapture: CFTimeInterval = 0
    private var refinements = 0

    private var bitrate = maxBitrate
    private var statFrames = 0
    private var statBytes = 0
    private var statDelays: [Double] = []
    private var timers: [DispatchSourceTimer] = []
    private var pointerTimer: DispatchSourceTimer?   // only while connected: 120 wake-ups a second
    private var lastHeard: CFTimeInterval = 0

    private var activity: NSObjectProtocol?
    private var airDropHold: Process?
    private var pointerImage = Data()    // last image sent, or about to be
    private var pointerState = Data()    // last position sent
    private var pointerNumber: UInt32 = 0
    private var pointerSent: [UInt32: CFTimeInterval] = [:]
    private var pointerDelays: [Double] = []
    private var shapeTimer: Timer?       // main thread
    // macOS says it will stop reporting the system cursor one day; the video then carries it again.
    private let drawsPointerRemotely = NSCursor.currentSystem != nil

    func start() {
        if !CGPreflightScreenCaptureAccess() {
            log("asking for screen recording permission")
            CGRequestScreenCaptureAccess()
        }
        queue.async {
            self.browse()
            self.connect()
        }
        timers = [every(0.25) { [weak self] in self?.refine() },
                  every(1) { [weak self] in self?.heartbeat() },
                  every(2) { [weak self] in self?.adapt() }]
    }

    // MARK: what the user can change

    func setEnabled(_ on: Bool) {
        queue.async {
            guard on != self.enabled else { return }
            if on {
                self.enabled = true
                self.report(.searching)
                self.connect()
            } else {
                self.pause("En pausa")
            }
        }
    }

    /// New picture size, or switching between extending and copying.
    func pictureChanged() {
        queue.async {
            self.size = Preferences.size
            self.restartSource()
        }
    }

    private func restartSource() {
        guard source != nil else { return }
        removeSource()
        queue.asyncAfter(deadline: .now() + 0.7) {
            if self.connected, self.source == nil { self.startSource() }
        }
    }

    func sideChanged() { queue.async { self.place() } }

    func targetChanged() {
        queue.async {
            guard self.enabled else { return }
            if let current = self.connection { self.disconnected(current) } else { self.connect() }
        }
    }

    /// Main thread, on the way out.
    func stop() {
        queue.sync { if connected { connection?.sendMessage(.bye, Data([0])) } }
        Thread.sleep(forTimeInterval: 0.3)
    }

    private func pause(_ why: String) {
        enabled = false
        if let current = connection {
            if connected { current.sendMessage(.bye, Data([0])) }
            connection = nil
            queue.asyncAfter(deadline: .now() + 0.3) { current.cancel() }
        }
        wentOffline()
        teardown?.cancel()
        removeSource()
        report(.paused(why))
    }

    private func report(_ state: LinkState) {
        log("state \(state)")
        DispatchQueue.main.async {
            self.watchCursorShape(state == .connected && self.drawsPointerRemotely)
            self.onState?(state)
        }
    }

    private func every(_ seconds: Double, _ work: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(1))
        timer.setEventHandler(handler: work)
        timer.resume()
        return timer
    }

    // MARK: connection

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: linkService, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self = self else { return }
            self.found = [:]
            for result in results {
                if case .service(let name, _, _, _) = result.endpoint { self.found[name] = result.endpoint }
            }
            let names = self.found.keys.sorted()
            log("found \(names)")
            DispatchQueue.main.async { self.onFound?(names) }
            self.connect()
        }
        browser.stateUpdateHandler = { log("browser \($0)") }
        browser.start(queue: queue)
        self.browser = browser
    }

    /// Where jobs go: the same Mac as the screen, on its other service.
    func jobEndpoint(found names: [String]) -> NWEndpoint? {
        if !Preferences.host.isEmpty { return .hostPort(host: NWEndpoint.Host(Preferences.host), port: linkJobPort) }
        guard let name = Preferences.receiver.isEmpty ? names.first : Preferences.receiver else { return nil }
        return .service(name: name, type: linkJobService, domain: "local.", interface: nil)
    }

    private var target: NWEndpoint? {
        if !Preferences.host.isEmpty { return .hostPort(host: NWEndpoint.Host(Preferences.host), port: linkPort) }
        if !Preferences.receiver.isEmpty { return found[Preferences.receiver] }
        return found.keys.sorted().first.flatMap { found[$0] }
    }

    private func connect() {
        guard enabled, connection == nil, let endpoint = target else { return }
        let next = NWConnection(to: endpoint, using: linkParameters())
        connection = next
        next.stateUpdateHandler = { [weak self] state in
            guard let self = self, self.connection === next else { return }
            switch state {
            case .ready:
                self.wentOnline(next)
            case .waiting, .failed:
                self.disconnected(next)
            default:
                break
            }
        }
        next.start(queue: queue)
    }

    private func wentOnline(_ current: NWConnection) {
        connected = true
        lastHeard = CACurrentMediaTime()
        needsKeyframe = true
        inFlight.removeAll()
        pictureArrived = false
        (pointerImage, pointerState) = (Data(), Data())
        pointerSent.removeAll()
        // Without this App Nap may slow the timers of a background app.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "driving the iMac")
        holdAirDropOff()
        teardown?.cancel()
        if drawsPointerRemotely { pointerTimer = every(1.0 / 120) { [weak self] in self?.sendPointer() } }
        report(.connected)
        current.readMessages({ [weak self] type, payload in
            guard let self = self, self.connection === current else { return }
            self.lastHeard = CACurrentMediaTime()
            switch type {
            case .hello where payload.count == 4:
                self.greeted(CGSize(width: Int(payload.u16(at: 0)), height: Int(payload.u16(at: 2))))
            case .ack where payload.count == 4:
                self.acknowledged(payload.u32(at: 0))
            case .cursor where payload.count == 4:
                if let sent = self.pointerSent.removeValue(forKey: payload.u32(at: 0)) {
                    self.pointerDelays.append(CACurrentMediaTime() - sent)
                }
            case .bye:
                self.pause("Has pulsado Esc en el iMac")
            default:
                break
            }
        }, ended: { [weak self] in self?.disconnected(current) })
    }

    private func greeted(_ size: CGSize) {
        guard size.width >= 640, size.height >= 480 else { return log("odd panel \(size)") }
        let changed = size != panel
        panel = size
        DispatchQueue.main.async { self.onPanel?(size) }
        if source == nil { startSource() } else if changed { restartSource() } else { dirty = true; pump() }
    }

    private func wentOffline() {
        connected = false
        pointerTimer?.cancel()
        pointerTimer = nil
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        (airDropHold?.standardInput as? Pipe)?.fileHandleForWriting.closeFile()
        airDropHold = nil
    }

    /// The system service turns AirDrop off while a process called imac-pantalla exists (it causes Wi-Fi
    /// stalls). This helper exists only while connected and ends by itself if the app dies.
    private func holdAirDropOff() {
        guard airDropHold == nil else { return }
        let helper = Process()
        helper.executableURL = Bundle.main.url(forAuxiliaryExecutable: "imac-pantalla")
        helper.standardInput = Pipe()
        do { try helper.run() } catch { return log("helper: \(error)") }
        airDropHold = helper
    }

    private func disconnected(_ old: NWConnection) {
        guard connection === old else { return }
        connection = nil
        old.cancel()
        let wasConnected = connected
        wentOffline()
        if wasConnected { report(.searching) }
        // Keep the virtual display through short Wi-Fi drops so windows stay where they are.
        if source != nil, teardown == nil || teardown!.isCancelled {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, !self.connected else { return }
                self.removeSource()
                self.teardown = nil
            }
            teardown = work
            queue.asyncAfter(deadline: .now() + 15, execute: work)
        }
        queue.asyncAfter(deadline: .now() + 2) { self.connect() }
    }

    private func heartbeat() {
        guard connected, let current = connection else { return }
        if CACurrentMediaTime() - lastHeard > silenceLimit {
            log("iMac silent")
            return disconnected(current)
        }
        current.sendMessage(.ping, Data([0]))
    }

    // MARK: pointer

    /// Main thread: AppKit owns the cursor.
    private func watchCursorShape(_ on: Bool) {
        shapeTimer?.invalidate()
        shapeTimer = nil
        guard on else { return }
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.sendPointerImage() }
        RunLoop.main.add(timer, forMode: .common)
        shapeTimer = timer
    }

    private func sendPointerImage() {
        guard let cursor = NSCursor.currentSystem else { return }
        let size = cursor.image.size, hotSpot = cursor.hotSpot
        // Twice the points, so the shape stays sharp when it is scaled up for a copied Retina screen.
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { return }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        cursor.image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
        queue.async {
            guard self.connected, let scale = self.scale else { return }
            var payload = Data()
            for value in [size.width, size.height, hotSpot.x, hotSpot.y] {
                payload.append(u16: UInt16(max(0, value * scale)))
            }
            payload.append(png)
            guard payload != self.pointerImage else { return }
            self.pointerImage = payload
            self.pointerState = Data()     // redraw at the new hot spot
            self.connection?.sendMessage(.cursorImage, payload)
        }
    }

    /// Picture pixels per point of the streamed display: 1 for our own display, more when copying.
    private var scale: CGFloat? {
        guard let source = source else { return nil }
        return CGFloat(source.width) / CGDisplayBounds(source.id).width
    }

    private func sendPointer() {
        guard connected, !pointerImage.isEmpty, let source = source, let scale = scale,
              let location = CGEvent(source: nil)?.location else { return }
        let bounds = CGDisplayBounds(source.id)
        var state = Data([0, 0, 0, 0, 0])
        if bounds.contains(location), cursorVisible?() != 0 {
            state = Data([1])
            state.append(u16: UInt16((location.x - bounds.minX) * scale))
            state.append(u16: UInt16((location.y - bounds.minY) * scale))
        }
        guard state != pointerState else { return }
        pointerState = state
        pointerNumber &+= 1
        pointerSent[pointerNumber] = CACurrentMediaTime()
        var payload = Data()
        payload.append(u32: pointerNumber)
        payload.append(state)
        connection?.sendMessage(.cursor, payload)
    }

    // MARK: virtual display and capture

    private func startSource() {
        let picture = size.pixels(for: panel)
        if Preferences.mirror {
            let main = CGMainDisplayID()
            let shown = CGDisplayBounds(main).size
            let fit = min(CGFloat(picture.width) / shown.width, CGFloat(picture.height) / shown.height)
            source = Source(id: main, virtual: nil,
                            width: Int(shown.width * fit) & ~1, height: Int(shown.height * fit) & ~1)
        } else {
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.queue = queue
            descriptor.name = "Mac Revive"
            descriptor.maxPixelsWide = UInt32(picture.width)
            descriptor.maxPixelsHigh = UInt32(picture.height)
            descriptor.sizeInMillimeters = CGSize(width: 597, height: 597 * picture.height / picture.width)
            descriptor.vendorID = 0x1EAF
            descriptor.productID = 0x2713
            // One serial per size: macOS remembers the mode of a display it has seen before.
            descriptor.serialNum = picture.width == 2560 ? 1 : UInt32(picture.width)
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = 0
            settings.modes = [CGVirtualDisplayMode(width: UInt(picture.width), height: UInt(picture.height),
                                                   refreshRate: Double(framesPerSecond))]
            guard let created = CGVirtualDisplay(descriptor: descriptor), created.apply(settings) else {
                return report(.problem("macOS no ha creado la pantalla extra"))
            }
            source = Source(id: created.displayID, virtual: created, width: picture.width, height: picture.height)
        }
        guard let started = source else { return }
        log("\(started.virtual == nil ? "copying display" : "virtual display") \(started.id) \(started.width)x\(started.height)")
        pointerImage = Data()     // its size depends on the scale of this source
        pointerState = Data()
        startEncoder(width: started.width, height: started.height)
        startCapture()
        queue.asyncAfter(deadline: .now() + 0.7) { self.place() }
    }

    private func removeSource() {
        stream?.stopCapture { _ in }
        stream = nil
        if let encoder = encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        latest = nil
        dirty = false
        inFlight.removeAll()
        if source != nil { log("source removed") }
        source = nil
    }

    private func place() {
        let side = Preferences.side
        guard side != .asIs, let id = source?.virtual?.displayID else { return }
        let main = CGDisplayBounds(CGMainDisplayID())
        let own = CGDisplayBounds(id)
        let origin = side == .left ? CGPoint(x: -own.width, y: main.height - own.height)
            : side == .right ? CGPoint(x: main.width, y: main.height - own.height)
            : CGPoint(x: (main.width - own.width) / 2, y: -own.height)
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success else { return }
        CGConfigureDisplayOrigin(configuration, id, Int32(origin.x), Int32(origin.y))
        let result = CGCompleteDisplayConfiguration(configuration, .forSession)
        log("placed \(side.rawValue): \(result.rawValue) \(CGDisplayBounds(id).origin)")
    }

    private func startCapture() {
        guard let wanted = source else { return }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            self.queue.async {
                guard self.source?.id == wanted.id, self.stream == nil else { return }
                guard let target = content?.displays.first(where: { $0.displayID == wanted.id }) else {
                    if let error = error {
                        self.report(.problem("Falta el permiso de grabación de pantalla"))
                        log("content error: \(error)")
                    }
                    self.queue.asyncAfter(deadline: .now() + 1) { self.startCapture() }
                    return
                }
                let config = SCStreamConfiguration()
                config.width = wanted.width
                config.height = wanted.height
                config.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
                config.queueDepth = 6
                config.showsCursor = !self.drawsPointerRemotely
                let stream = SCStream(filter: SCContentFilter(display: target, excludingWindows: []),
                                      configuration: config, delegate: self)
                do {
                    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                } catch {
                    return log("stream output: \(error)")
                }
                stream.startCapture { error in
                    if let error = error { log("capture failed: \(error)") } else { log("capture started") }
                }
                self.stream = stream
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, stream === self.stream, let image = CMSampleBufferGetImageBuffer(sample) else { return }
        latest = image
        dirty = true
        lastCapture = CACurrentMediaTime()
        refinements = 0
        pump()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("capture stopped: \(error)")
        queue.async {
            guard self.stream === stream else { return }
            self.stream = nil
            self.startCapture()
        }
    }

    // MARK: encoding

    private func startEncoder(width: Int, height: Int) {
        // Not the "low latency rate control" mode: the iMac can only decode that stream on its CPU
        // (6 ms a frame instead of 2, and about 10 ms more from capture to acknowledgement).
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &encoder)
        guard status == noErr, let encoder = encoder else { return log("encoder failed \(status)") }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: true,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 3600,
            kVTCompressionPropertyKey_ExpectedFrameRate: framesPerSecond,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in properties {
            let result = VTSessionSetProperty(encoder, key: key, value: value as CFTypeRef)
            if result != noErr { log("encoder property \(key) rejected: \(result)") }
        }
        needsKeyframe = true
    }

    private func pump() {
        guard connected, dirty, inFlight.count < maxInFlight, let image = latest, let encoder = encoder else { return }
        dirty = false
        sequence &+= 1
        let number = sequence
        inFlight[number] = CACurrentMediaTime()
        let forced = needsKeyframe
        needsKeyframe = false
        let options = forced ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let target = connection
        VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: image,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            self?.queue.async { self?.encoded(number, status, sample, for: target) }
        }
    }

    private func encoded(_ number: UInt32, _ status: OSStatus, _ sample: CMSampleBuffer?, for target: NWConnection?) {
        guard let target = target, target === connection else { return }
        guard status == noErr, let sample = sample, let block = CMSampleBufferGetDataBuffer(sample) else {
            inFlight[number] = nil
            needsKeyframe = true
            return log("encode dropped \(status)")
        }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[CFString: Any]]
        let keyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

        var payload = Data()
        payload.append(u32: number)
        payload.append(keyframe ? 1 : 0)
        if keyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            for index in 0..<2 {
                var pointer: UnsafePointer<UInt8>?
                var length = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &length, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                payload.append(u16: UInt16(length))
                payload.append(pointer!, count: length)
            }
        }
        // Append straight from the encoder's buffer: no zero-filled temporary in between.
        var contiguous = 0, total = 0
        var start: UnsafeMutablePointer<CChar>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &contiguous, totalLengthOut: &total,
                                    dataPointerOut: &start)
        if let start = start, contiguous == total {
            payload.append(UnsafeRawPointer(start).assumingMemoryBound(to: UInt8.self), count: total)
        } else {
            var bytes = Data(count: total)
            _ = bytes.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: $0.baseAddress!)
            }
            payload.append(bytes)
        }
        statFrames += 1
        statBytes += payload.count
        target.sendMessage(.video, payload)
    }

    private func acknowledged(_ number: UInt32) {
        if let sent = inFlight.removeValue(forKey: number) { statDelays.append(CACurrentMediaTime() - sent) }
        // The iMac cannot place the pointer before its first frame, so send the position again.
        if !pictureArrived { (pictureArrived, pointerState) = (true, Data()) }
        pump()
    }

    /// A still screen produces no frames: resend it a few times so text sharpens.
    private func refine() {
        guard connected, latest != nil, inFlight.isEmpty, refinements < 3,
              CACurrentMediaTime() - lastCapture > 0.2 else { return }
        refinements += 1
        dirty = true
        pump()
    }

    /// Lower the bitrate when Wi-Fi makes frames queue up, raise it when there is room.
    private func adapt() {
        guard connected else { return }
        var stats = LinkStats()
        let delays = statDelays.sorted()
        if !delays.isEmpty {
            let median = delays[delays.count / 2]
            let worst = delays[delays.count * 95 / 100]
            if delays.count >= 60 { stats.picture = median * 1000 }   // only while something moves
            log(String(format: "fps %.0f  %.1f Mbit/s  delay median %.0f ms  p95 %.0f ms  target %d",
                       Double(statFrames) / 2, Double(statBytes) * 8 / 2_000_000,
                       median * 1000, worst * 1000, bitrate / 1_000_000))
            var next = bitrate
            if median > 0.09 { next = max(minBitrate, bitrate * 3 / 4) }
            else if median < 0.045 { next = min(maxBitrate, bitrate + 2_000_000) }
            if next != bitrate, let encoder = encoder {
                bitrate = next
                VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate,
                                     value: bitrate as CFNumber)
            }
        }
        if !pointerDelays.isEmpty {
            let sorted = pointerDelays.sorted()
            // A handful of moves says nothing about the delay.
            if sorted.count >= 20 { stats.pointer = sorted[sorted.count / 2] * 1000 }
            log(String(format: "cursor %d moves  delay median %.0f ms  p95 %.0f ms", sorted.count,
                       sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000))
        }
        pointerDelays.removeAll()
        pointerSent = pointerSent.filter { CACurrentMediaTime() - $0.value < 2 }
        statFrames = 0
        statBytes = 0
        statDelays.removeAll()
        DispatchQueue.main.async { self.onStats?(stats) }
    }
}
