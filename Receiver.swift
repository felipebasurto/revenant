// Revenant receiver. Runs on the old Intel Mac (macOS 10.15 or later): decodes the stream and shows it full screen.
// Also runs at the login screen. The window only exists on screen while the MacBook is connected,
// so the login window is never covered otherwise. Esc or Cmd-Q hands the iMac back. SIGUSR1 saves the current frame to /tmp/imac-pantalla.png.
import AppKit
import AVFoundation
import CoreImage
import IOKit.pwr_mgt
import Network
import VideoToolbox

final class KeyWindow: NSWindow {
    var giveBack: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || (event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "q") {
            giveBack?()
        }
    }
}

final class Receiver: NSObject, NSApplicationDelegate {
    private let queue = DispatchQueue(label: "receiver", qos: .userInteractive)
    private let video = AVSampleBufferDisplayLayer()
    // The pointer is drawn here instead of travelling inside the video, so it keeps up with the hand.
    private let pointer = CALayer()
    private var pointerSize = CGSize.zero
    private var pointerHotSpot = CGPoint.zero
    private struct PointerNews { let state: Data; let video: CMVideoDimensions; let from: NWConnection }
    private var pointerShown: PointerNews?      // main thread
    private var pointerNews: PointerNews?       // the newest one not drawn yet, guarded by the lock
    private let pointerLock = NSLock()
    private var window: KeyWindow!
    private var panel = CGSize.zero      // pixels
    private var listener: NWListener?
    private var client: NWConnection?
    private var quickListener: NWListener?
    private var quickLink: NWConnection?
    private var format: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?
    private var lastFrame: CVImageBuffer?
    private let painter = PatchPainter()
    private var patched = 0
    private var patchSeconds = 0.0
    private var refreshAsked: CFTimeInterval = 0
    private var decoded = 0
    private var failed = 0
    private var decodeSeconds = 0.0
    private var activity: NSObjectProtocol?
    private var snapshotSignal: DispatchSourceSignal?
    private var giveBackSignal: DispatchSourceSignal?
    private var lastHeard: CFTimeInterval = 0
    private var watchdog: DispatchSourceTimer?
    private let sound = SoundPlayer()
    private var statusItem: NSStatusItem?

    private func showReceiverMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "Revenant"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Listo para recibir la pantalla", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Abre Revenant en el otro Mac", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Salir de Revenant Receptor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    /// Called directly: at the login screen AppKit never reports "did finish launching".
    func start() {
        log("start, uid \(getuid()), screens \(NSScreen.screens.count)")
        if !testing, getuid() != 0, !FileManager.default.fileExists(atPath: Pairing.machine.path) {
            showReceiverMenu()
        }
        let screen = (NSScreen.main ?? NSScreen.screens.first)!
        let frame = screen.frame
        panel = testing ? CGSize(width: 2560, height: 1440)
            : CGSize(width: frame.width * screen.backingScaleFactor, height: frame.height * screen.backingScaleFactor)
        window = KeyWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .black
        // Esc hands the iMac back: the MacBook pauses, and this app keeps listening for the next time.
        window.giveBack = { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                guard let client = self.client else { return }
                client.sendMessage(.bye, Data([0]))
                self.queue.asyncAfter(deadline: .now() + 0.3) { self.drop(client) }
            }
        }
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        video.frame = view.bounds
        video.videoGravity = .resizeAspect
        view.layer!.addSublayer(video)
        pointer.anchorPoint = .zero
        pointer.isHidden = true
        view.layer!.addSublayer(pointer)
        window.contentView = view
        window.canBecomeVisibleWithoutLogin = true
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        signal(SIGUSR1, SIG_IGN)
        snapshotSignal = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: queue)
        snapshotSignal?.setEventHandler { [weak self] in self?.saveSnapshot() }
        snapshotSignal?.resume()
        // SIGUSR2 does what Esc does, for checking it from the MacBook.
        signal(SIGUSR2, SIG_IGN)
        giveBackSignal = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        giveBackSignal?.setEventHandler { [weak self] in self?.window.giveBack?() }
        giveBackSignal?.resume()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self = self, let client = self.client,
                  CACurrentMediaTime() - self.lastHeard > silenceLimit else { return }
            log("client silent")
            self.drop(client)
        }
        timer.resume()
        watchdog = timer

        listen()
        listenForQuick()
    }

    private func listen() {
        do {
            let listener = try NWListener(using: linkParameters(), on: linkPort)
            listener.stateUpdateHandler = { state in
                log("listener \(state)")
                // Exit so launchd starts again; the port may still belong to the login-screen copy.
                if case .failed = state { exit(1) }
            }
            if !testing { listener.service = NWListener.Service(type: linkService) }   // under the computer's own name
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            log("cannot listen: \(error)")
            exit(1)
        }
    }

    /// Pointer and sound have their own connection. Without it they still arrive, along with the picture.
    private func listenForQuick() {
        guard let listener = try? NWListener(using: linkParameters(.interactiveVoice), on: linkQuickPort) else {
            return log("no quick port")
        }
        listener.stateUpdateHandler = { log("quick listener \($0)") }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self = self else { return }
            connection.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    guard self.client != nil else { return connection.cancel() }
                    self.quickLink?.cancel()
                    self.quickLink = connection
                    connection.readMessages({ [weak self] type, payload in
                        if type == .cursor { self?.movePointer(payload, from: connection) }
                        if type == .sound { self?.play(payload, from: connection) }
                    }, ended: { connection.cancel() })
                case .failed:
                    connection.cancel()
                default:
                    break
                }
            }
            connection.start(queue: self.queue)
        }
        listener.start(queue: queue)
        quickListener = listener
    }

    private func play(_ payload: Data, from connection: NWConnection) {
        guard client != nil else { return }     // the last packets of one that has left
        let wifi = connection.currentPath?.usesInterfaceType(.wifi) ?? true
        sound.play(payload, wifi: wifi) { connection.sendMessage(.sound, $0) }
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            log("client \(state)")
            switch state {
            case .ready:
                // Only a peer that completed the keyed handshake replaces the current one.
                self.client?.cancel()
                self.client = connection
                self.resetDecoder()
                (self.decoded, self.failed, self.decodeSeconds) = (0, 0, 0)
                (self.patched, self.patchSeconds) = (0, 0)
                self.lastHeard = CACurrentMediaTime()
                self.show(connected: true)
                var hello = Data()
                hello.append(u16: UInt16(self.panel.width))
                hello.append(u16: UInt16(self.panel.height))
                hello.append(1)
                hello.append(getuid() != 0 || testing ? 1 : 0)      // no sound at the login screen
                connection.sendMessage(.hello, hello)
                connection.readMessages({ [weak self] type, payload in
                    guard let self = self else { return }
                    if self.client === connection { self.lastHeard = CACurrentMediaTime() }
                    switch type {
                    case .video: self.handle(payload, from: connection)
                    case .patch: self.handlePatch(payload, from: connection)
                    case .ping: connection.sendMessage(.ping, payload)
                    case .bye: self.drop(connection)
                    case .cursor: self.movePointer(payload, from: connection)
                    case .cursorImage: self.setPointerImage(payload)
                    case .sound: self.play(payload, from: connection)
                    case .volume: self.sound.setVolume(payload)
                    default: break
                    }
                }, ended: { [weak self] in self?.drop(connection) })
            case .failed, .cancelled:
                self.drop(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func drop(_ connection: NWConnection) {
        guard client === connection else { return }
        log("disconnected")
        client = nil
        connection.cancel()
        quickLink?.cancel()
        quickLink = nil
        sound.stop()
        resetDecoder()
        show(connected: false)
    }

    private func show(connected: Bool) {
        guard !testing else { return }
        DispatchQueue.main.async {
            if connected {
                var wake = IOPMAssertionID(0)
                IOPMAssertionDeclareUserActivity("MacBook connected" as CFString, kIOPMUserActiveLocal, &wake)
                self.activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "showing the MacBook screen")
                self.window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                NSCursor.setHiddenUntilMouseMoves(true)
                self.reportWindow(after: 2)
            } else {
                self.reportWindow(after: 2)
                self.video.flushAndRemoveImage()
                self.pointer.isHidden = true
                self.window.orderOut(nil)
                if let activity = self.activity { ProcessInfo.processInfo.endActivity(activity) }
                self.activity = nil
            }
        }
    }

    /// Evidence for the log: is the window really what the screen shows?
    private func reportWindow(after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            log("window visible \(self.window.isVisible) unobstructed \(self.window.occlusionState.contains(.visible))")
        }
    }

    private func movePointer(_ payload: Data, from connection: NWConnection) {
        let data = Data(payload)
        guard data.count == 9, let format = format else { return }
        pointerLock.lock()
        let waiting = pointerNews != nil
        pointerNews = PointerNews(state: data, video: CMVideoFormatDescriptionGetDimensions(format), from: connection)
        pointerLock.unlock()
        // Drawing falls behind when moves arrive faster than it draws: only the newest one matters.
        if waiting { return }
        DispatchQueue.main.async {
            self.pointerLock.lock()
            let news = self.pointerNews
            self.pointerNews = nil
            self.pointerLock.unlock()
            guard let newest = news else { return }
            self.pointerShown = newest
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.placePointer()
            CATransaction.commit()
            CATransaction.flush()
            newest.from.sendMessage(.cursor, newest.state.prefix(4))
        }
    }

    /// Main thread, inside a transaction. Also after a new shape: it may arrive later than its first position.
    private func placePointer() {
        guard let shown = pointerShown else { return }
        let x = CGFloat(shown.state.u16(at: 5)), y = CGFloat(shown.state.u16(at: 7))
        let area = AVMakeRect(aspectRatio: CGSize(width: Int(shown.video.width), height: Int(shown.video.height)),
                              insideRect: window.contentView!.bounds)
        let scale = area.width / CGFloat(shown.video.width)
        pointer.isHidden = shown.state[4] != 1
        pointer.frame = CGRect(x: area.minX + (x - pointerHotSpot.x) * scale,
                               y: area.maxY - (y - pointerHotSpot.y + pointerSize.height) * scale,
                               width: pointerSize.width * scale, height: pointerSize.height * scale)
    }

    private func setPointerImage(_ payload: Data) {
        let data = Data(payload)
        guard data.count > 8, let image = NSBitmapImageRep(data: data.subdata(in: 8..<data.count))?.cgImage else { return }
        let size = CGSize(width: Int(data.u16(at: 0)), height: Int(data.u16(at: 2)))
        let hotSpot = CGPoint(x: Int(data.u16(at: 4)), y: Int(data.u16(at: 6)))
        DispatchQueue.main.async {
            (self.pointerSize, self.pointerHotSpot) = (size, hotSpot)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.pointer.contents = image
            self.placePointer()
            CATransaction.commit()
        }
    }

    private func resetDecoder() {
        if let decoder = decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        format = nil
        lastFrame = nil
    }

    /// The next frames build on the one that failed, so nothing is right again until a whole picture arrives.
    private func askForRefresh(_ connection: NWConnection) {
        guard CACurrentMediaTime() - refreshAsked > 0.25 else { return }
        refreshAsked = CACurrentMediaTime()
        connection.sendMessage(.refresh, Data([0]))
    }

    // Payload: u32 sequence, then what Patch.swift describes.
    private func handlePatch(_ payload: Data, from connection: NWConnection) {
        let data = Data(payload)
        guard data.count > 4 else { return }
        let began = CACurrentMediaTime()
        if let frame = lastFrame, let picture = painter.paint(data.dropFirst(4), over: frame) {
            present(picture)
            patched += 1
            patchSeconds += CACurrentMediaTime() - began
            if patched == 1 || patched % 300 == 0 {
                log(String(format: "patched %d, %.1f ms per patch", patched, patchSeconds * 1000 / Double(patched)))
            }
        } else {
            log("bad patch")
            askForRefresh(connection)
        }
        acknowledge(data.u32(at: 0), since: began, to: connection)
    }

    private func acknowledge(_ sequence: UInt32, since began: CFTimeInterval, to connection: NWConnection) {
        var ack = Data()
        ack.append(u32: sequence)
        ack.append(u32: UInt32((CACurrentMediaTime() - began) * 1_000_000))
        connection.sendMessage(.ack, ack)
    }

    // Payload: u32 sequence, u8 keyframe, [u16 n, SPS, u16 n, PPS] on keyframes, AVCC data.
    private func handle(_ payload: Data, from connection: NWConnection) {
        let data = Data(payload)
        guard data.count > 5 else { return }
        let sequence = data.u32(at: 0)
        var offset = 5
        if data[4] == 1 {
            var sets: [[UInt8]] = []
            for _ in 0..<2 {
                let length = Int(data.u16(at: offset))
                offset += 2
                sets.append([UInt8](data[offset..<offset + length]))
                offset += length
            }
            updateFormat(sps: sets[0], pps: sets[1])
        }
        let began = CACurrentMediaTime()
        if decode(data.dropFirst(offset)) { decoded += 1 } else { failed += 1; askForRefresh(connection) }
        decodeSeconds += CACurrentMediaTime() - began
        if decoded == 1 || (decoded + failed) % 300 == 0 {
            log(String(format: "decoded %d failed %d, %.1f ms per frame", decoded, failed,
                       decodeSeconds * 1000 / Double(max(1, decoded + failed))))
        }
        acknowledge(sequence, since: began, to: connection)
    }

    private func updateFormat(sps: [UInt8], pps: [UInt8]) {
        var description: CMFormatDescription?
        let status = sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [s.baseAddress!, p.baseAddress!],
                    parameterSetSizes: [s.count, p.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
        }
        guard status == noErr, let newFormat = description else { return log("bad parameter sets \(status)") }
        if let format = format, CMFormatDescriptionEqual(format, otherFormatDescription: newFormat) { return }
        resetDecoder()
        format = newFormat
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                          kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let created = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: newFormat,
            decoderSpecification: [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary,
            imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decoder)
        let size = CMVideoFormatDescriptionGetDimensions(newFormat)
        var hardware: CFBoolean?
        if let decoder = decoder {
            VTSessionCopyProperty(decoder, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                  allocator: nil, valueOut: &hardware)
        }
        log("decoder \(size.width)x\(size.height) status \(created) hardware \(hardware.map(CFBooleanGetValue) ?? false)")
    }

    private func decode(_ frame: Data) -> Bool {
        guard let decoder = decoder, let format = format, !frame.isEmpty else { return false }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: frame.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: frame.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let buffer = block else { return false }
        _ = frame.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: buffer,
                                          offsetIntoDestination: 0, dataLength: frame.count)
        }
        var sample: CMSampleBuffer?
        var size = frame.count
        CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: buffer, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let input = sample else { return false }

        var ok = false
        // No async flag: the handler has run by the time this returns.
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: input, flags: [], infoFlagsOut: nil) {
            [weak self] status, _, image, _, _ in
            guard status == noErr, let image = image else { return }
            ok = true
            self?.present(image)
        }
        return ok
    }

    private func present(_ image: CVImageBuffer) {
        lastFrame = image
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                     formatDescriptionOut: &description)
        guard let format = description else { return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let output = sample,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(output, createIfNecessary: true)
        else { return }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(first,
                             Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        if video.status == .failed { video.flush() }
        video.enqueue(output)
    }

    private func saveSnapshot() {
        DispatchQueue.main.async {
            log("pointer hidden \(self.pointer.isHidden) frame \(self.pointer.frame) image \(self.pointer.contents != nil)")
        }
        guard let frame = lastFrame else { return log("no frame to save") }
        let image = CIImage(cvImageBuffer: frame)
        let url = URL(fileURLWithPath: "/tmp/imac-pantalla.png")
        do {
            try CIContext().writePNGRepresentation(of: image, to: url, format: .RGBA8,
                                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            log("snapshot saved, decoded \(decoded) failed \(failed)")
        } catch {
            log("snapshot failed: \(error)")
        }
    }
}

/// A manual installation runs in the user's session. Never prompt at the login window.
func acceptInvitation() -> Bool {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.title = "Enlazar este Mac"
    panel.message = "En el Mac nuevo, abre Revenant y envía la invitación. Elige aquí el archivo Enlazar.revenant que has recibido de tu propio Mac."
    panel.prompt = "Enlazar"
    panel.allowedFileTypes = ["revenant"]
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    while panel.runModal() == .OK, let url = panel.url {
        do {
            let key = try Pairing.read(url)
            try Pairing.save(key, to: Pairing.personal)
            let done = NSAlert()
            done.messageText = "Este Mac está listo"
            done.informativeText = "Deja Revenant abierto en los dos Macs. Para volver a usar este Mac, pulsa Esc. Borra las copias de la invitación, porque dan acceso a la conexión."
            done.addButton(withTitle: "Continuar")
            done.runModal()
            return true
        } catch {
            let alert = NSAlert()
            alert.messageText = "No se pudo guardar la invitación"
            alert.informativeText = "Elige el archivo .revenant del Mac nuevo. Si ya hay una clave en este Mac, se conservará."
            alert.runModal()
        }
    }
    return false
}

let logs = NSHomeDirectory() + "/Library/Logs"
if !testing {
    try? FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
    freopen(logs + "/imac-pantalla.log", "a", stderr)
}
setvbuf(stderr, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let receiver = Receiver()
app.delegate = receiver
app.finishLaunching()
if Pairing.key == nil {
    guard !testing, getuid() != 0, acceptInvitation() else { exit(0) }
}
receiver.start()
app.run()
