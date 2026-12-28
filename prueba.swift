// Run by prueba.sh. First, blocks must come out exactly as they went in, and sound clean. Then the real sender and receiver talk to each
// other while something moves on the extra display, never on this Mac's own screen: the log shows how long each change takes.
import AppKit
import AVFoundation
import CoreVideo

setvbuf(stderr, nil, _IONBF, 0)
setvbuf(stdout, nil, _IONBF, 0)

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FALLA: \(what)"); exit(1) }
}

private func bytes(_ image: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(image, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    var all: [UInt8] = []
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!, stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
        for row in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
            all.append(contentsOf: UnsafeRawBufferPointer(start: base + row * stride, count: CVPixelBufferGetWidth(image)))
        }
    }
    return all
}

/// A copy of `image` (or grey) with some pixels changed.
private func picture(_ width: Int, _ height: Int, from image: CVPixelBuffer? = nil, changes: Int) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
    let new = made!
    let old = image.map(bytes)
    CVPixelBufferLockBaseAddress(new, [])
    var at = 0
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(new, plane)!, stride = CVPixelBufferGetBytesPerRowOfPlane(new, plane)
        for row in 0..<CVPixelBufferGetHeightOfPlane(new, plane) {
            for x in 0..<width { base.storeBytes(of: old?[at + x] ?? 128, toByteOffset: row * stride + x, as: UInt8.self) }
            at += width
        }
        for _ in 0..<changes {
            let row = Int.random(in: 0..<CVPixelBufferGetHeightOfPlane(new, plane)), x = Int.random(in: 0..<width)
            base.storeBytes(of: UInt8.random(in: 16...235), toByteOffset: row * stride + x, as: UInt8.self)
        }
    }
    CVPixelBufferUnlockBaseAddress(new, [])
    return new
}

func checkBlocks() {
    // Sizes that end in the middle of a block, too.
    for (width, height) in [(2560, 1440), (2214, 1440), (1366, 768), (66, 18), (2, 2)] {
        let maker = PatchMaker(), painter = PatchPainter()
        var shown = picture(width, height, changes: 50)      // what the video left there: not quite the original
        var source = picture(width, height, changes: 50)
        maker.sentAsVideo(source)
        for round in 0..<20 {
            let next = picture(width, height, from: source, changes: round)
            let before = bytes(source), after = bytes(next)
            switch maker.changes(in: next, limit: 10_000_000) {
            case .nothing: check(before == after, "cambio sin ver a \(width)x\(height)")
            case .tooBig: check(false, "parche demasiado grande a \(width)x\(height)")
            case .patch(let patch):
                guard let painted = painter.paint(patch, over: shown) else { return check(false, "parche ilegible") }
                let result = bytes(painted)
                check(zip(before, after).enumerated().allSatisfy { $0.element.0 == $0.element.1 || result[$0.offset] == $0.element.1 },
                      "cambio mal pintado a \(width)x\(height)")
                maker.sentAsPatch(next)
                shown = painted
            }
            source = next
        }
        while let patch = maker.refinement(limit: 200_000) { shown = painter.paint(patch, over: shown)! }
        check(bytes(shown) == bytes(source), "la imagen quieta no acaba siendo exacta a \(width)x\(height)")

        // The network is not trusted to be well formed.
        guard case .patch(let good) = maker.changes(in: picture(width, height, from: source, changes: 9), limit: 10_000_000)
        else { continue }
        for _ in 0..<200 {
            var bad = good
            bad[Int.random(in: 0..<bad.count)] = UInt8.random(in: 0...255)
            _ = painter.paint(bad.prefix(Int.random(in: 0...bad.count)), over: shown)
        }
        check(painter.paint(good, over: picture(width + 64, height, changes: 0)) == nil, "parche de otro tamaño aceptado")
    }
    print("Bloques: exactos.")
}

/// Ten minutes in simulated time: a network that delivers in fits, at first half a second late, and two clocks that
/// differ by 0.01 %.
func checkSound() {
    let sound = sound_create(48000, 44100, 0.06)!
    var arrivals: [Double] = [], next = 0.0, sent = 0, time = 0.0
    var left = [Float](repeating: 0, count: 128), right = left, heard: [Double] = []
    while time < 600 {
        while next <= time {
            arrivals.append(max(arrivals.last ?? 0, next + .random(in: 0...0.03) + max(0, 0.5 - next / 4)))
            next += 256 / 48000 * 1.0001
        }
        while let first = arrivals.first, first <= time {
            arrivals.removeFirst()
            let packet = (0..<512).map { $0 % 2 == 0 ? Int16(16000 * sin(2 * .pi * 997 * Double(sent + $0 / 2) / 48000)) : 0 }
            check(sound_write(sound, packet, 256), "el sonido no cabe")
            sent += 256
        }
        sound_render(sound, &left, &right, 128)
        check(right.allSatisfy { $0 == 0 }, "los canales de sonido se mezclan")
        time += 128 / 44100
        if time > 5 { check(sound_ahead(sound) < 0.15, "el sonido va con retraso") }
        if time > 599 { heard += left.map(Double.init) }
    }
    check(sound_gaps(sound) == 0, "el sonido se corta \(sound_gaps(sound)) veces")
    // What is left of a piece after taking the tone out, trying a little to each side of its frequency.
    let piece = Array(heard.suffix(2048)), power = piece.reduce(0) { $0 + $1 * $1 }
    let noise = stride(from: 995.0, through: 999.0, by: 0.01).map { tone -> Double in
        var (cc, ss, cs, xc, xs) = (0.0, 0.0, 0.0, 0.0, 0.0)
        for (n, x) in piece.enumerated() {
            let c = cos(2 * .pi * tone * Double(n) / 44100), s = sin(2 * .pi * tone * Double(n) / 44100)
            (cc, ss, cs, xc, xs) = (cc + c * c, ss + s * s, cs + c * s, xc + x * c, xs + x * s)
        }
        let whole = cc * ss - cs * cs
        return (power - (xc * ss - xs * cs) / whole * xc - (xs * cc - xc * cs) / whole * xs) / power
    }.min()!
    check(power > 1 && noise < 1e-6, String(format: "el sonido sale sucio: %.0f dB", 10 * log10(noise)))
    sound_free(sound)
    print(String(format: "Sonido: sin cortes, ruido %.0f dB.", 10 * log10(noise)))
}

/// A soft tone. Nothing for a moment first, until the sound is being taken and this Mac is quiet.
func playTone(seconds: Double) {
    let engine = AVAudioEngine()
    var frame = 0
    let source = AVAudioSourceNode(format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!) { _, _, count, list in
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            let out = buffer.mData!.assumingMemoryBound(to: Float.self)
            for n in 0..<Int(count) { out[n] = frame + n < 48000 ? 0 : 0.05 * Float(sin(2 * .pi * 440 * Double(frame + n) / 48000)) }
        }
        frame += Int(count)
        return noErr
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: nil)
    guard (try? engine.start()) != nil else { return print("FALLA: no puedo sonar") }
    wait(seconds + 1)
    engine.stop()
}

/// Something that moves: a small square, as when typing, or a page of text that scrolls.
final class Mover: NSView {
    var step = 0
    let page: Bool
    private lazy var lines = (0..<400).map { n in (0..<14).map { col in String(UInt32(truncatingIfNeeded: (n * 14 + col) * 2654435761), radix: 36) }.joined(separator: " ") + " \(n)" }
    // Cache the page so drawing thousands of glyphs never sets the benchmark frame rate.
    private lazy var sheet: NSImage = {
        let image = NSImage(size: NSSize(width: bounds.width, height: 400 * 16))
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: image.size)
        NSColor.textBackgroundColor.setFill()
        rect.fill()
        for row in 0..<400 {
            let text = (0..<3).map { self.lines[(row + $0) % 400] }.joined(separator: "  ")
            (text as NSString).draw(at: NSPoint(x: 6, y: rect.height - CGFloat(row + 1) * 16),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.textColor])
        }
        image.unlockFocus()
        return image
    }()
    init(frame: NSRect, page: Bool) { self.page = page; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }
    func prepare() { if page && bounds.width > 1500 { _ = sheet } }
    @objc func tick(_ link: CADisplayLink) { step += 1; needsDisplay = true }
    override func draw(_ rect: NSRect) {
        if !page { NSColor(white: step % 2 == 0 ? 0.35 : 0.55, alpha: 1).setFill(); bounds.fill(); return }
        // Keep the original small-window load. Rasterizing at Retina scale otherwise
        // changes the antialiasing and the number of bytes each patch needs.
        if bounds.width <= 1500 {
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            let shift = step * 5
            for row in 0...Int(bounds.height / 16) {
                (lines[(row + shift / 16) % lines.count] as NSString)
                    .draw(at: NSPoint(x: 6, y: bounds.height - CGFloat(row * 16) + CGFloat(shift % 16) - 16),
                          withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.textColor])
            }
            return
        }
        let top = bounds.height + CGFloat(step * 5 % 6400)
        sheet.draw(at: NSPoint(x: 0, y: top - 6400), from: .zero, operation: .copy, fraction: 1)
        if top > 6400 { sheet.draw(at: NSPoint(x: 0, y: top - 12800), from: .zero, operation: .copy, fraction: 1) }
    }
}

func move(page: Bool, seconds: Double, on screen: NSScreen, region: NSRect? = nil) {
    let frame = region ?? (page ? screen.visibleFrame : NSRect(x: screen.frame.minX + 200, y: screen.frame.minY + 200, width: 10, height: 16))
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    let view = Mover(frame: NSRect(origin: .zero, size: frame.size), page: page)
    view.prepare()
    (window.ignoresMouseEvents, window.isReleasedWhenClosed, window.contentView) = (true, false, view)
    if region != nil { window.level = .floating }
    window.setFrame(frame, display: false)
    window.orderFrontRegardless()
    let link = view.displayLink(target: view, selector: #selector(Mover.tick))
    link.add(to: .main, forMode: .common)
    let end = Date() + seconds
    while Date() < end {
        wait(0.05)
        // If the extra display goes away, macOS moves its windows to this Mac's screen.
        if window.screen?.localizedName != screen.localizedName { print("FALLA: la pantalla extra ha desaparecido"); break }
    }
    link.invalidate()
    window.close()
}

if CommandLine.arguments.contains("bloques") { checkBlocks(); checkSound(); exit(0) }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
// Exercise an already running sender without creating another connection or playing audio.
if CommandLine.arguments.contains("--cable") {
    guard let screen = NSScreen.screens.first(where: { $0.localizedName == "Revenant" }) else { exit(1) }
    for height: CGFloat in [150, 1170] {
        print(Date(), height)
        let region = NSRect(x: screen.frame.minX + 50, y: screen.frame.minY + 100, width: 900, height: height)
        move(page: true, seconds: 7, on: screen, region: region)
        wait(2)
    }
    print(Date(), screen.visibleFrame.size)
    move(page: true, seconds: 10, on: screen, region: screen.visibleFrame)
    wait(2)
    exit(0)
}
let engine = Engine()
engine.start()
/// Lets AppKit work, too: without its events it does not learn of new displays.
func wait(_ seconds: Double) {
    let end = Date() + seconds
    while Date() < end {
        if let event = app.nextEvent(matching: .any, until: min(end, Date() + 0.05), inMode: .default, dequeue: true) { app.sendEvent(event) }
    }
}

if let at = CommandLine.arguments.firstIndex(of: "sonido") {     // sound alone, against another Mac
    wait(2)
    playTone(seconds: Double(CommandLine.arguments[at + 1])!)
    engine.stop()
    exit(0)
}

var extra: NSScreen?
for _ in 0..<80 where extra == nil {
    wait(0.1)
    extra = NSScreen.screens.first { $0.localizedName == "Revenant" }
}
guard let screen = extra else { print("FALLA: no aparece la pantalla extra"); engine.stop(); exit(1) }
wait(2)
print("— Cambio pequeño, como al escribir")
move(page: false, seconds: 5, on: screen)
print("— Pantalla quieta")
wait(2)
print("— Página entera en movimiento")
move(page: true, seconds: 5, on: screen)
print("— Sonido")
playTone(seconds: 5)
engine.stop()
