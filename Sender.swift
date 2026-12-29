// Revenant sender. Runs on the MacBook: finds the old Mac, adds a virtual display (or copies the main one)
// and streams it there.
// All mutable state is confined to `queue`.
import AppKit
import Network
import ScreenCaptureKit
import VideoToolbox

let framesPerSecond: Int32 = 60
let maxInFlight = 3          // frames sent but not yet decoded; more would only add delay
let wifiBitrate = 16_000_000  // more looks the same here and adds delay
let wireBitrate = 40_000_000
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
}

/// Where the iMac stands next to the MacBook; `asIs` leaves the macOS arrangement alone.
enum Side: String, CaseIterable {
    case asIs, left, above, right
    var name: String {
        switch self {
        case .asIs: return L("side.auto")
        case .left: return L("side.left")
        case .above: return L("side.above")
        case .right: return L("side.right")
        }
    }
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
    /// Sound comes out of the old Mac's speakers.
    static var sound: Bool {
        get { UserDefaults.standard.bool(forKey: "sound") }
        set { UserDefaults.standard.set(newValue, forKey: "sound") }
    }
    /// Typed address, for networks where discovery does not get through; empty means discover.
    static var host: String {
        get { UserDefaults.standard.string(forKey: "address") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "address") }
    }
}

enum LinkState: Equatable {
    case searching, connected, permission
    case paused(String)
    case problem(String)
}

/// Recent values weigh more; good enough to compare two ways of sending.
struct Average {
    private(set) var value = 0.0
    private(set) var count = 0
    mutating func add(_ sample: Double) {
        count += 1
        value += (sample - value) / Double(min(count, 50))
    }
}

/// Medians over the last two seconds, in milliseconds.
struct LinkStats {
    var picture: Double?
    var pointer: Double?
    var sound: Double?
}

final class Engine: NSObject {
    var onConnection: ((Bool, String?) -> Void)?
    var onState: ((LinkState) -> Void)?     // called on the main thread
    var onStats: ((LinkStats) -> Void)?     // called on the main thread
    var onFound: (([String]) -> Void)?      // called on the main thread: old Macs seen on the network
    var onPanel: ((CGSize) -> Void)?        // called on the main thread

    private let queue = DispatchQueue(label: "sender", qos: .userInteractive)
    private let captureQueue = DispatchQueue(label: "capture", qos: .userInteractive)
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
    private var wires: [String: NWInterface] = [:]   // old Macs that can be reached by cable
    private var brokenWire: String?                  // that cable did not work; forgotten when the network changes
    private var candidate: NWConnection?             // by cable, to replace the current one once it works
    private var retryDelay = 0.1
    private var onlineSince: CFTimeInterval = 0
    private var teardown: DispatchWorkItem?
    private var stream: DisplayCapture?
    private var encoder: VTCompressionSession?
    private var size = Preferences.size

    private var latest: CVImageBuffer?
    private var dirty = false            // `latest` has not been sent yet
    private var needsKeyframe = true
    private var sequence: UInt32 = 0
    private enum Kind { case video, patch, refinement }
    /// `work` is what it cost on this side; the acknowledgement brings what it cost on the other.
    private struct Flight { let since: CFTimeInterval; let kind: Kind; var work: Double }
    private var inFlight: [UInt32: Flight] = [:]
    private var encoding = 0             // frames inside the encoder
    private let patches = PatchMaker()
    private var patching = false         // the other Mac takes patches, and they are faster than video there
    private var patchWork = Average(), videoWork = Average()      // both Macs, without the network
    private var credit = 0.0             // bytes that patches may use right now
    private var creditTime: CFTimeInterval = 0
    private var pictureArrived = false   // the iMac has decoded a frame of this connection
    private var cableCapture = false // accessed only on captureQueue
    private var broadMotion = false
    private var lastWasVideo = false
    private var lastCapture: CFTimeInterval = 0
    private var dirtySince: CFTimeInterval = 0
    private var refinements = 0
    private var lastRefine: CFTimeInterval = 0

    private var wired = false
    private var maxBitrate: Int { wired ? wireBitrate : wifiBitrate }
    private var bitrate = wifiBitrate
    private var recentDelays: [Double] = []
    private var statFrames = 0
    private var statPatches = 0
    private var statBytes = 0
    private var statDelays: [Double] = []
    private var timers: [DispatchSourceTimer] = []
    private var pointerTimer: DispatchSourceTimer?   // only while connected: 120 wake-ups a second, more while it moves
    private var pointerMoved: CFTimeInterval = 0
    private var pointerFast = false
    private var quickLink: NWConnection?             // for pointer and sound, once it works
    private let sound = SoundCapture()
    private var playsSound = false                   // the other Mac does
    private var soundWaiting = 0                     // packets the network has not taken yet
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
        if #available(macOS 11, *), !CGPreflightScreenCaptureAccess() {
            log("asking for screen recording permission")
            CGRequestScreenCaptureAccess()
        }
        sound.onSound = { [weak self] payload in self?.queue.async { self?.sendSound(payload) } }
        sound.onVolume = { [weak self] payload in self?.queue.async { self?.connection?.sendMessage(.volume, payload) } }
        queue.async {
            self.browse()
            self.connect()
        }
        timers = [every(0.25) { [weak self] in self?.refine() },
                  every(1) { [weak self] in self?.heartbeat() },
                  every(0.5) { [weak self] in self?.adapt() },
                  every(2) { [weak self] in self?.reportStats() }]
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
                self.pause(L("status.paused"))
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
        // After a failed virtual display the user can still explicitly choose mirroring.
        guard source != nil || connected else { return }
        removeSource()
        queue.asyncAfter(deadline: .now() + 0.7) {
            if self.connected, self.source == nil { self.startSource() }
        }
    }

    func sideChanged() { queue.async { self.place() } }

    func soundChanged() { queue.async { self.routeSound() } }

    func targetChanged() {
        queue.async {
            guard self.enabled else { return }
            if let current = self.connection { self.disconnected(current) } else { self.connect() }
        }
    }

    /// Main thread, on the way out.
    func stop() {
        queue.sync {
            enabled = false
            if connected { connection?.sendMessage(.bye, Data([0])) }
        }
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
            (self.found, self.wires, self.brokenWire) = ([:], [:], nil)
            for result in results {
                guard case .service(let name, _, _, _) = result.endpoint else { continue }
                self.found[name] = result.endpoint
                // Ethernet, USB or a Thunderbolt cable between both Macs.
                self.wires[name] = result.interfaces.first {
                    $0.type != .wifi && ($0.name.hasPrefix("en") || $0.name.hasPrefix("bridge"))
                }
            }
            let names = self.found.keys.sorted()
            log("found \(names), by cable \(self.wires.mapValues { $0.name })")
            DispatchQueue.main.async { self.onFound?(names) }
            self.connect()
            self.moveToWire()
        }
        browser.stateUpdateHandler = { log("browser \($0)") }
        browser.start(queue: queue)
        self.browser = browser
    }

    private var targetName: String? {
        Preferences.receiver.isEmpty ? found.keys.sorted().first : Preferences.receiver
    }

    private var target: NWEndpoint? {
        if !Preferences.host.isEmpty { return .hostPort(host: NWEndpoint.Host(Preferences.host), port: linkPort) }
        return targetName.flatMap { found[$0] }
    }

    /// The cable that reaches the target, if there is one. For a typed address macOS picks the way.
    private var wire: NWInterface? {
        guard Preferences.host.isEmpty, let wire = targetName.flatMap({ wires[$0] }), wire.name != brokenWire else { return nil }
        return wire
    }

    private func connect() {
        guard enabled, connection == nil, let endpoint = target else { return }
        connection = open(endpoint, over: wire)
    }

    /// A cable was plugged in while on Wi-Fi: open the new way first and leave the old one when it works.
    private func moveToWire() {
        guard connected, !wired, candidate == nil, let wire = wire, let endpoint = target else { return }
        log("trying the cable, \(wire.name)")
        candidate = open(endpoint, over: wire)
    }

    private func open(_ endpoint: NWEndpoint, over wire: NWInterface?) -> NWConnection {
        let parameters = linkParameters()
        parameters.requiredInterface = wire
        let next = NWConnection(to: endpoint, using: parameters)
        next.stateUpdateHandler = { [weak self] state in
            guard let self = self, self.connection === next || self.candidate === next else { return }
            switch state {
            case .ready:
                if self.candidate === next {
                    let old = self.connection
                    (self.connection, self.candidate) = (next, nil)     // before wentOffline, which drops any candidate
                    self.wentOffline()
                    old?.cancel()
                }
                self.wentOnline(next)
            case .waiting, .failed:
                if let wire = wire { self.brokenWire = wire.name }
                if self.candidate === next {
                    self.candidate = nil
                    next.cancel()
                } else {
                    self.disconnected(next)
                }
            default:
                break
            }
        }
        // An unplugged cable is known at once; no need to wait for the silence.
        next.viabilityUpdateHandler = { [weak self] viable in
            guard let self = self, !viable, self.wired, self.connected, self.connection === next else { return }
            log("cable unplugged")
            self.disconnected(next)
        }
        next.start(queue: queue)
        return next
    }

    private func openQuickLink(beside current: NWConnection) {
        guard case .hostPort(let host, _)? = current.currentPath?.remoteEndpoint else { return }
        let parameters = linkParameters(.interactiveVoice)
        let link = NWConnection(host: host, port: linkQuickPort, using: parameters)
        link.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                guard self.connection === current, self.connected else { return link.cancel() }
                self.quickLink = link
                link.readMessages({ [weak self] type, payload in
                    if type == .cursor, payload.count == 4 { self?.pointerDrawn(payload.u32(at: 0)) }
                    if type == .sound { self?.soundHeard(payload) }
                }, ended: { [weak self] in
                    link.cancel()
                    // They go with the picture from here on.
                    if self?.quickLink === link { self?.quickLink = nil }
                })
            case .waiting, .failed:
                link.cancel()
            default:
                break
            }
        }
        link.start(queue: queue)
    }

    private func wentOnline(_ current: NWConnection) {
        connected = true
        (lastHeard, onlineSince) = (CACurrentMediaTime(), CACurrentMediaTime())
        needsKeyframe = true
        inFlight.removeAll()
        patching = false        // until it says hello
        (patchWork, videoWork) = (Average(), Average())
        wired = !(current.currentPath?.usesInterfaceType(.wifi) ?? true)
        log(wired ? "by cable" : "by Wi-Fi")
        setBitrate(maxBitrate)
        pictureArrived = false
        (pointerImage, pointerState) = (Data(), Data())
        pointerSent.removeAll()
        // Without this App Nap may slow the timers of a background app.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "driving the iMac")
        if !wired { holdAirDropOff() }
        teardown?.cancel()
        if drawsPointerRemotely {
            pointerFast = false
            pointerTimer = every(1.0 / 120) { [weak self] in self?.sendPointer() }
        }
        soundWaiting = 0
        openQuickLink(beside: current)
        let cable = wired
        captureQueue.async { self.cableCapture = cable }
        let peer: String?
        if case .service(let name, _, _, _) = current.endpoint { peer = name } else { peer = nil }
        DispatchQueue.main.async { self.onConnection?(cable, peer) }
        report(.connected)
        current.readMessages({ [weak self] type, payload in
            guard let self = self, self.connection === current else { return }
            self.lastHeard = CACurrentMediaTime()
            switch type {
            case .hello where payload.count >= 4:
                self.patching = payload.count > 4 && payload[payload.startIndex + 4] == 1
                self.playsSound = payload.count > 5 && payload[payload.startIndex + 5] == 1
                self.routeSound()
                self.greeted(CGSize(width: Int(payload.u16(at: 0)), height: Int(payload.u16(at: 2))))
            case .ack where payload.count >= 4:
                self.acknowledged(payload.u32(at: 0), work: payload.count >= 8 ? Double(payload.u32(at: 4)) / 1_000_000 : 0)
            case .refresh:
                log("whole picture asked for")
                self.needsKeyframe = true
                self.markDirty()
                self.pump()
            case .cursor where payload.count == 4:
                self.pointerDrawn(payload.u32(at: 0))
            case .sound:
                self.soundHeard(payload)
            case .bye:
                self.pause(L("status.escape"))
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
        if source == nil { startSource() }
        else if changed { restartSource() }
        else if stream == nil { startCapture() }
        else { markDirty(); pump() }
        moveToWire()
    }

    private func wentOffline() {
        connected = false
        playsSound = false
        routeSound()
        pointerTimer?.cancel()
        pointerTimer = nil
        quickLink?.cancel()
        quickLink = nil
        candidate?.cancel()
        candidate = nil
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        (airDropHold?.standardInput as? Pipe)?.fileHandleForWriting.closeFile()
        airDropHold = nil
    }

    /// The system service turns AirDrop off while a process called imac-pantalla exists (it causes Wi-Fi
    /// stalls). This helper exists only while connected and ends by itself if the app dies.
    private func holdAirDropOff() {
        guard airDropHold == nil, let tool = Bundle.main.url(forAuxiliaryExecutable: "imac-pantalla") else { return }
        let helper = Process()
        helper.executableURL = tool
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
        // Quick at first, since most drops are short; slower while the other Mac stays away.
        if wasConnected, CACurrentMediaTime() - onlineSince > 5 { retryDelay = 0.1 }
        queue.asyncAfter(deadline: .now() + retryDelay) { self.connect() }
        retryDelay = min(2, retryDelay * 2)
    }

    private func heartbeat() {
        guard connected, let current = connection else { return }
        if CACurrentMediaTime() - lastHeard > silenceLimit {
            log("iMac silent")
            return disconnected(current)
        }
        current.sendMessage(.ping, Data([0]))
    }

    // MARK: sound

    private func routeSound() { sound.set(connected && playsSound && Preferences.sound) }

    private func sendSound(_ payload: Data) {
        // After a third of a second without network it would be late anyway.
        guard connected, soundWaiting < 60, let link = quickLink ?? connection else { return }
        soundWaiting += 1
        link.sendMessage(.sound, payload) { [weak self] _ in self?.soundWaiting -= 1 }
    }

    private func soundHeard(_ payload: Data) {
        if payload.count == 8 { sound.heard(payload.u32(at: 0), in: payload.u32(at: 4)) }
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

    private func pointerDrawn(_ number: UInt32) {
        if let sent = pointerSent.removeValue(forKey: number) { pointerDelays.append(CACurrentMediaTime() - sent) }
    }

    /// Looks at the pointer more often while it moves.
    private func watchPointer(fast: Bool) {
        guard fast != pointerFast else { return }
        pointerFast = fast
        let interval = fast ? (wired ? 0.002 : 0.004) : 1.0 / 120
        pointerTimer?.schedule(deadline: .now() + interval, repeating: interval, leeway: .microseconds(fast ? 200 : 1000))
    }

    private func sendPointer() {
        if pointerFast, CACurrentMediaTime() - pointerMoved > 0.3 { watchPointer(fast: false) }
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
        pointerMoved = CACurrentMediaTime()
        watchPointer(fast: true)
        pointerNumber &+= 1
        pointerSent[pointerNumber] = CACurrentMediaTime()
        var payload = Data()
        payload.append(u32: pointerNumber)
        payload.append(state)
        (quickLink ?? connection)?.sendMessage(.cursor, payload)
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
            let classes = ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"]
            guard classes.allSatisfy({ NSClassFromString($0) != nil }) else {
                return report(.problem(L("status.virtualFailed")))
            }
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.queue = queue
            descriptor.name = "Revenant"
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
                return report(.problem(L("status.virtualFailed")))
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
        stream?.endCapture()
        stream = nil
        if let encoder = encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        latest = nil
        dirty = false
        encoding = 0
        patches.reset()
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
        guard let wanted = source, stream == nil else { return }
        if #available(macOS 12.3, *) {
            startScreenCaptureKit(wanted)
        } else {
            let capture = LegacyCapture()
            guard capture.start(display: wanted.id, width: wanted.width, height: wanted.height,
                                cursor: !drawsPointerRemotely, fps: framesPerSecond,
                                sender: queue, captureQueue: captureQueue, frame: { [weak self] capture, image in
                self?.receiveFrame(image, from: capture, broad: false)
            }, stopped: { [weak self] capture in
                guard let self, self.stream === capture else { return }
                self.stream = nil
                self.report(.problem(L("status.captureFailed")))
            }) else {
                if #available(macOS 11, *), CGPreflightScreenCaptureAccess() {
                    return report(.problem(L("status.captureFailed")))
                }
                return report(.permission)
            }
            stream = capture
            log("CoreGraphics capture started")
            if connected { report(.connected) }
        }
    }

    @available(macOS 12.3, *)
    private func startScreenCaptureKit(_ wanted: Source) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            self.queue.async {
                guard self.source?.id == wanted.id, self.stream == nil else { return }
                guard let target = content?.displays.first(where: { $0.displayID == wanted.id }) else {
                    if let error = error {
                        self.report(.permission)
                        log("content error: \(error)")
                    }
                    self.queue.asyncAfter(deadline: .now() + 1) { self.startCapture() }
                    return
                }
                let config = SCStreamConfiguration()
                config.width = wanted.width
                config.height = wanted.height
                // Any limit makes ScreenCaptureKit hold each frame back, about 7 ms at 1/60, and lose some.
                // Only a screen that is faster than the other Mac's needs one.
                let refresh = CGDisplayCopyDisplayMode(wanted.id)?.refreshRate ?? 0
                config.minimumFrameInterval = refresh > 61 ? CMTime(value: 1, timescale: framesPerSecond) : .zero
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
                config.queueDepth = 8     // the last picture sent is kept, to compare with
                config.showsCursor = !self.drawsPointerRemotely
                let stream = SCStream(filter: SCContentFilter(display: target, excludingWindows: []),
                                      configuration: config, delegate: self)
                do {
                    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.captureQueue)
                } catch {
                    self.report(.problem(L("status.captureFailed")))
                    return log("stream output: \(error)")
                }
                stream.startCapture { error in
                    self.queue.async {
                        guard self.stream === stream else { return }
                        if let error {
                            log("capture failed \(error)")
                            self.stream = nil
                            if self.connected {
                                self.report(CGPreflightScreenCaptureAccess() ? .problem(L("status.captureFailed")) : .permission)
                            }
                        } else {
                            log("capture started")
                            if self.connected { self.report(.connected) }
                        }
                    }
                }
                self.stream = stream
            }
        }
    }

    private func receiveFrame(_ image: CVPixelBuffer, from stream: DisplayCapture, broad: Bool) {
        let arrived = CACurrentMediaTime()
        if !broad {
            CVPixelBufferLockBaseAddress(image, .readOnly)
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        }
        queue.async { [self] in
            guard stream === self.stream else { return }
            self.broadMotion = broad && self.wired && self.lastWasVideo && arrived - self.lastCapture < 0.035
            self.latest = image
            (self.dirty, self.dirtySince, self.lastCapture) = (true, arrived, arrived)
            self.refinements = 0
            if self.wired && self.patching {
                // Debounce the final capture instead of waiting for the 250 ms fallback timer.
                self.queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, self.lastCapture == arrived else { return }
                    self.refine()
                }
            }
            self.pump()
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
        var properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            // None on a schedule: a whole picture is a burst that delays what follows, and the receiver asks when it needs one.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int32.max,
            kVTCompressionPropertyKey_ExpectedFrameRate: framesPerSecond,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        if #available(macOS 11, *) {
            properties[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] = true
        }
        for (key, value) in properties {
            let result = VTSessionSetProperty(encoder, key: key, value: value as CFTypeRef)
            if result != noErr { log("encoder property \(key) rejected: \(result)") }
        }
        setBitrate(bitrate)
        needsKeyframe = true
    }

    private func setBitrate(_ value: Int) {
        bitrate = value
        guard let encoder = encoder else { return }
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate, value: value as CFNumber)
        // The average alone lets it save up while little moves, or while patches do the work, and then send
        // double for seconds, which clogs the Wi-Fi.
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_DataRateLimits, value: [value / 8 * 3 / 2, 1] as CFArray)
    }

    /// Patches may use more than video does, because they save the encoder's time, but not without end:
    /// what is left over goes as video. The most at once is a fortieth of a second of it, 100 KB on Wi-Fi.
    private func patchRoom() -> Double {
        let rate = Double(bitrate) / 8 * (wired ? 7 : 2)
        let now = CACurrentMediaTime()
        // Allow sustained scrolling over Ethernet without growing the largest burst.
        let burst = wired ? min(500_000, rate / 40) : rate / 40
        credit = min(burst, credit + rate * (now - creditTime))
        creditTime = now
        return credit
    }

    private func sendPatch(_ patch: Data, _ kind: Kind, since: CFTimeInterval, work: Double) {
        sequence &+= 1
        inFlight[sequence] = Flight(since: since, kind: kind, work: work)
        credit -= Double(patch.count)
        var payload = Data(capacity: patch.count + 4)
        payload.append(u32: sequence)
        payload.append(patch)
        statPatches += 1
        statBytes += payload.count
        connection?.sendMessage(.patch, payload)
    }

    private func markDirty() { (dirty, dirtySince) = (true, CACurrentMediaTime()) }

    private func pump() {
        guard connected, dirty, inFlight.count < maxInFlight, let image = latest, let encoder = encoder else { return }
        let began = CACurrentMediaTime()
        if patching, !needsKeyframe, !broadMotion {
            lastWasVideo = false
            switch patches.changes(in: image, limit: Int(max(0, patchRoom()))) {
            case .nothing:
                dirty = false
                return
            case .patch(let patch):
                // It would overtake a frame still in the encoder, which then would paint over it. `encoded` comes back here.
                if encoding > 0 { return }
                dirty = false
                patches.sentAsPatch(image)
                return sendPatch(patch, .patch, since: dirtySince, work: CACurrentMediaTime() - began)
            case .tooBig:
                break
            }
        }
        dirty = false
        lastWasVideo = true
        patches.sentAsVideo(image)
        encoding += 1
        sequence &+= 1
        let number = sequence
        inFlight[number] = Flight(since: dirtySince, kind: .video, work: 0)
        let forced = needsKeyframe
        needsKeyframe = false
        let options = forced ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let target = connection
        VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: image,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            let work = CACurrentMediaTime() - began
            self?.queue.async {
                guard let self = self, self.encoder === encoder else { return }
                self.encoding -= 1
                self.inFlight[number]?.work = work
                self.encoded(number, status, sample, for: target)
                self.pump()
            }
        }
    }

    private func encoded(_ number: UInt32, _ status: OSStatus, _ sample: CMSampleBuffer?, for target: NWConnection?) {
        guard let target = target, target === connection else { return }
        guard status == noErr, let sample = sample, let block = CMSampleBufferGetDataBuffer(sample) else {
            inFlight[number] = nil
            needsKeyframe = true
            markDirty()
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

    private func acknowledged(_ number: UInt32, work: Double) {
        if let sent = inFlight.removeValue(forKey: number) {
            let delay = CACurrentMediaTime() - sent.since
            recentDelays.append(delay)
            if sent.kind != .refinement { statDelays.append(delay) }
            if sent.kind == .patch { patchWork.add(sent.work + work) }
            if sent.kind == .video { videoWork.add(sent.work + work) }
        }
        // The iMac cannot place the pointer before its first frame, so send the position again.
        if !pictureArrived { (pictureArrived, pointerState) = (true, Data()) }
        pump()
        refine()
    }

    /// A still screen produces no frames. Meanwhile replace what went as video with the exact pixels, a piece at a
    /// time so that the next change does not wait. Without patches, resend the picture a few times: text sharpens.
    private func refine() {
        guard connected, latest != nil, inFlight.isEmpty, !dirty, CACurrentMediaTime() - lastCapture > (wired && patching ? 0.045 : 0.2) else { return }
        if patching {
            let room = patchRoom()
            guard room > 0, let patch = patches.refinement(limit: Int(room)) else { return }
            return sendPatch(patch, .refinement, since: CACurrentMediaTime(), work: 0)
        }
        guard refinements < 3, CACurrentMediaTime() - lastRefine > 0.2 else { return }
        refinements += 1
        lastRefine = CACurrentMediaTime()
        markDirty()
        pump()
    }

    /// Lower the bitrate when the network makes frames queue up, raise it when there is room.
    private func adapt() {
        guard connected else { return }
        // On an old Mac that is slow at patches, video is the better way. It decides by itself.
        if patching, patchWork.count >= 30, videoWork.count >= 30, patchWork.value > videoWork.value {
            log(String(format: "patches %.0f ms, video %.0f ms: video only", patchWork.value * 1000, videoWork.value * 1000))
            patching = false
        }
        guard !recentDelays.isEmpty else { return }
        let median = recentDelays.sorted()[recentDelays.count / 2]
        recentDelays.removeAll()
        if median > 0.09 { setBitrate(max(minBitrate, bitrate * 3 / 4)) }
        else if median < 0.045, bitrate < maxBitrate { setBitrate(min(maxBitrate, bitrate + maxBitrate / 16)) }
    }

    private func reportStats() {
        guard connected else { return }
        var stats = LinkStats()
        let delays = statDelays.sorted()
        if !delays.isEmpty {
            let median = delays[delays.count / 2]
            let worst = delays[delays.count * 95 / 100]
            if delays.count >= 60 { stats.picture = median * 1000 }   // only while something moves
            log(String(format: "video %.0f/s  patches %.0f/s  %.1f Mbit/s  delay median %.1f ms  p95 %.1f ms  target %d",
                       Double(statFrames) / 2, Double(statPatches) / 2, Double(statBytes) * 8 / 2_000_000,
                       median * 1000, worst * 1000, bitrate / 1_000_000)
                + String(format: "  work: patch %.1f ms, video %.1f ms", patchWork.value * 1000, videoWork.value * 1000))
        }
        if !pointerDelays.isEmpty {
            let sorted = pointerDelays.sorted()
            // A handful of moves says nothing about the delay.
            if sorted.count >= 20 { stats.pointer = sorted[sorted.count / 2] * 1000 }
            log(String(format: "cursor %d moves  delay median %.0f ms  p95 %.0f ms", sorted.count,
                       sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000))
        }
        if let delay = sound.takeDelay() {
            stats.sound = delay * 1000
            log(String(format: "sound delay %.0f ms", delay * 1000))
        }
        pointerDelays.removeAll()
        pointerSent = pointerSent.filter { CACurrentMediaTime() - $0.value < 2 }
        statFrames = 0
        statPatches = 0
        statBytes = 0
        statDelays.removeAll()
        DispatchQueue.main.async { self.onStats?(stats) }
    }
}

@available(macOS 12.3, *)
extension SCStream: DisplayCapture {
    func endCapture() { stopCapture { _ in } }
}

@available(macOS 12.3, *)
extension Engine: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = CMSampleBufferGetImageBuffer(sample) else { return }
        // Frames arrive while the GPU is still drawing them, and locking waits for it, about 4 ms. Not on `queue`:
        // the pointer would wait too.
        // For a large redraw, let VideoToolbox wait for the GPU directly. Dirty rectangles
        // are hints, so only take this shortcut after an actual oversized change.
        let info = cableCapture ? CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]] : nil
        let rects = info?.first?[.dirtyRects] as? [NSValue]
        let broad = rects?.contains { value in
            let rect = value.rectValue
            return rect.width * rect.height > 2_700_000
        } ?? false
        receiveFrame(image, from: stream, broad: broad)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("capture stopped: \(error)")
        queue.async {
            guard self.stream === stream else { return }
            self.stream = nil
            self.startCapture()
        }
    }
}
