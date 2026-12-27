// The new Mac's side of the jobs: a queue that sends each file to the old Mac and saves what comes back
// next to the original.
import AppKit
import AVFoundation
import Network

enum JobKind: String {
    case video, transcribe
    var name: String { self == .video ? "Comprimir vídeo" : "Transcribir" }
}

struct JobItem: Identifiable {
    enum State { case waiting, running, done, failed }
    let id = UUID()
    let url: URL
    let kind: JobKind
    var state = State.waiting
    var status = "En cola"
    var fraction: Double?
    var outputs: [URL] = []
}

final class JobQueue: ObservableObject {
    @Published var items: [JobItem] = []        // main thread
    var endpoint: () -> NWEndpoint? = { nil }
    private var running: JobRun?

    func add(_ urls: [URL], _ kind: JobKind) {
        let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
        items.append(contentsOf: files.map { JobItem(url: $0, kind: kind) })
        startNext()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        if running?.item.id == id {
            running?.cancel()
            running = nil
        }
        startNext()
    }

    private func update(_ id: UUID, _ change: (inout JobItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    private func startNext() {
        guard running == nil, let item = items.first(where: { $0.state == .waiting }) else { return }
        guard let endpoint = endpoint() else {
            update(item.id) { $0.state = .failed; $0.status = "No veo el otro Mac" }
            return startNext()
        }
        update(item.id) { $0.state = .running; $0.status = "Conectando…" }
        let run = JobRun(item: item)
        run.changed = { [weak self] change in self?.update(item.id, change) }
        run.ended = { [weak self] in
            self?.running = nil
            self?.startNext()
        }
        running = run
        run.start(endpoint)
    }
}

/// One file's round trip. Network events arrive on `queue`; `changed` and `ended` are called on main.
private final class JobRun {
    let item: JobItem
    var changed: ((@escaping (inout JobItem) -> Void) -> Void)?
    var ended: (() -> Void)?

    private let queue = DispatchQueue(label: "job", qos: .utility)
    private var connection: NWConnection?
    private var watchdog: DispatchSourceTimer?
    private var lastHeard = Date()
    private var ready = false
    private var over = false
    private var activity: NSObjectProtocol?
    private var incoming: (file: URL, writer: FileHandle, suffix: String)?
    private var outputs: [URL] = []
    private var audio: URL?            // the sound of a video, taken out here to send only that
    private var kept = true             // false: the "compressed" video came out bigger

    init(item: JobItem) { self.item = item }

    func start(_ endpoint: NWEndpoint) {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "a job on the old Mac")
        // Background: the screen's frames go first on the Wi-Fi.
        let connection = NWConnection(to: endpoint, using: linkParameters(.background))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready: self.send()
            case .failed: self.finish("Se ha cortado la conexión")
            case .waiting: self.finish("El otro Mac no contesta. ¿Está encendido y con la sesión iniciada?")
            default: break
            }
        }
        connection.start(queue: queue)
        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        watchdog.schedule(deadline: .now() + 5, repeating: 5)
        watchdog.setEventHandler { [weak self] in
            guard let self = self else { return }
            if -self.lastHeard.timeIntervalSinceNow > (self.ready ? 60 : 15) { self.finish("El otro Mac ha dejado de responder") }
        }
        watchdog.resume()
        self.watchdog = watchdog
    }

    func cancel() { queue.async { self.finish(nil) } }

    private func send() {
        guard let connection = connection else { return }
        ready = true
        lastHeard = Date()
        connection.readMessages({ [weak self] type, payload in self?.handle(type, payload) },
                                ended: { [weak self] in self?.finish("Se ha cortado la conexión") })
        guard item.kind == .transcribe else { return upload(item.url) }
        show("Sacando el audio", nil)
        lastHeard = .distantFuture      // the other Mac has nothing to say meanwhile, and a slow disk may take minutes
        Task { ready(toSend: await soundOnly(of: item.url)) }
    }

    private func ready(toSend sound: URL?) {
        queue.async {
            self.audio = sound
            if self.over { return self.removeAudio() }
            self.lastHeard = Date()
            self.upload(sound ?? self.item.url)
        }
    }

    /// Transcribing needs no picture, and the sound of a video is a small part of it. Nil when there is no video in the
    /// file, or macOS cannot read it: then the whole file goes and ffmpeg takes care of it.
    private func soundOnly(of file: URL) async -> URL? {
        let asset = AVURLAsset(url: file)
        guard let pictures = try? await asset.loadTracks(withMediaType: .video), !pictures.isEmpty,
              let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("revenant-\(UUID().uuidString).m4a")
        (export.outputURL, export.outputFileType) = (target, .m4a)
        await export.export()
        if export.status == .completed { return target }
        try? FileManager.default.removeItem(at: target)
        return nil
    }

    private func removeAudio() {
        if let audio = audio { try? FileManager.default.removeItem(at: audio) }
        audio = nil
    }

    private func upload(_ file: URL) {
        guard let connection = connection else { return }
        let request = ["kind": item.kind.rawValue, "extension": file.pathExtension]
        connection.sendMessage(.job, (try? JSONSerialization.data(withJSONObject: request)) ?? Data())
        let size = max(1, (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1)
        var shown = -1
        connection.sendFile(file, progress: { [weak self] sent in
            self?.lastHeard = Date()
            let percent = sent * 100 / size
            guard percent != shown else { return }
            shown = percent
            self?.show("Enviando", Double(sent) / Double(size))
        }, done: { [weak self] ok in
            // A refusal arrives as a message of its own; it explains better than a failed send.
            if !ok { self?.queue.asyncAfter(deadline: .now() + 1) { self?.finish("No se ha podido leer o enviar el archivo") } }
        })
    }

    private func show(_ status: String, _ fraction: Double?) {
        DispatchQueue.main.async {
            self.changed? { $0.status = status; $0.fraction = fraction }
        }
    }

    private func handle(_ type: MessageType, _ payload: Data) {
        guard !over else { return }
        lastHeard = Date()
        let json = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
        switch type {
        case .progress:
            let fraction = json?["fraction"] as? Double ?? -1
            show(json?["note"] as? String ?? "", fraction >= 0 ? fraction : nil)
        case .result:
            guard let suffix = json?["suffix"] as? String, [" (comprimido).mp4", ".txt", ".srt"].contains(suffix) else {
                return finish("Respuesta rara del otro Mac")
            }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            FileManager.default.createFile(atPath: file.path, contents: nil)
            guard let writer = try? FileHandle(forWritingTo: file) else { return finish("No puedo guardar el resultado") }
            incoming = (file, writer, suffix)
        case .chunk:
            do { try incoming?.writer.write(contentsOf: payload) } catch { finish("No queda sitio en el disco") }
        case .end:
            save()
        case .done:
            finish(nil, succeeded: true)
        case .failed:
            finish(String(decoding: payload, as: UTF8.self))
        default:
            break
        }
    }

    private func save() {
        guard let received = incoming else { return }
        incoming = nil
        received.writer.closeFile()
        defer { try? FileManager.default.removeItem(at: received.file) }
        let size = { (url: URL) in (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        if item.kind == .video, size(URL(fileURLWithPath: received.file.path)) >= size(item.url) {
            kept = false
            return
        }
        let base = item.url.deletingPathExtension().lastPathComponent
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        // Next to the original; Downloads if that folder cannot be written. Never over an existing file.
        for folder in [item.url.deletingLastPathComponent(), downloads] {
            var target = folder.appendingPathComponent(base + received.suffix)
            var number = 2
            while FileManager.default.fileExists(atPath: target.path) {
                let parts = received.suffix.split(separator: ".", omittingEmptySubsequences: false)
                target = folder.appendingPathComponent(
                    "\(base)\(parts.dropLast().joined(separator: ".")) \(number).\(parts.last!)")
                number += 1
            }
            if (try? FileManager.default.copyItem(at: received.file, to: target)) != nil {
                outputs.append(target)
                return
            }
        }
        finish("No puedo guardar el resultado")
    }

    private func finish(_ problem: String?, succeeded: Bool = false) {
        guard !over else { return }
        over = true
        watchdog?.cancel()
        connection?.cancel()
        if let received = incoming { try? FileManager.default.removeItem(at: received.file) }
        removeAudio()
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        let outputs = self.outputs, kept = self.kept
        log("job \(item.kind.rawValue): \(problem ?? (succeeded ? "done" : "cancelled"))")
        DispatchQueue.main.async {
            if succeeded || problem != nil {
                self.changed? {
                    $0.state = problem == nil ? .done : .failed
                    $0.status = problem ?? (kept ? "Listo" : "Ya estaba bien comprimido; no se guarda nada")
                    $0.fraction = nil
                    $0.outputs = outputs
                }
                NSSound(named: problem == nil ? "Glass" : "Basso")?.play()
            }
            self.ended?()
        }
    }
}
