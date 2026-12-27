// Work the new Mac hands over to the old one: compressing a video or transcribing speech.
// One job at a time, at low priority so the screen stays smooth. Runs only inside a user session:
// media files are never parsed as root at the login screen.
import Foundation
import Network

final class JobServer {
    private final class Job {
        let connection: NWConnection
        let kind: String
        let folder: URL
        let input: URL
        var writer: FileHandle?
        var process: Process?
        var timer: DispatchSourceTimer?
        var activity: NSObjectProtocol?
        var note = ""
        var fraction = -1.0       // unknown
        var duration = 0.0
        var lastLines: [String] = []

        init(connection: NWConnection, kind: String, fileExtension: String) throws {
            self.connection = connection
            self.kind = kind
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("revenant-" + UUID().uuidString)
            input = folder.appendingPathComponent("input." + fileExtension)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: input.path, contents: nil)
            writer = try FileHandle(forWritingTo: input)
        }
    }

    private let queue = DispatchQueue(label: "jobs", qos: .utility)
    private let tools = NSHomeDirectory() + "/Library/Application Support/imac-pantalla/tools"
    private var listener: NWListener?
    private var current: Job?

    func start() {
        do {
            let listener = try NWListener(using: linkParameters(.background), on: linkJobPort)
            listener.service = NWListener.Service(type: linkJobService)
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { log("job listener \($0)") }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            log("cannot take jobs: \(error)")
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                connection.readMessages({ [weak self] type, payload in self?.handle(type, payload, from: connection) },
                                        ended: { [weak self] in self?.close(connection) })
            case .failed, .cancelled:
                self.close(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func handle(_ type: MessageType, _ payload: Data, from connection: NWConnection) {
        switch type {
        case .job:
            let request = (try? JSONSerialization.jsonObject(with: payload)) as? [String: String]
            guard current == nil else { return refuse(connection, "El otro Mac está con otro trabajo") }
            guard let kind = request?["kind"], kind == "video" || kind == "transcribe" else {
                return refuse(connection, "Trabajo desconocido")
            }
            let needed = kind == "video" ? ["ffmpeg"] : ["ffmpeg", "whisper-cli", "ggml-small.bin"]
            guard needed.allSatisfy({ FileManager.default.fileExists(atPath: tools + "/" + $0) }) else {
                return refuse(connection, "Faltan las herramientas en el otro Mac")
            }
            // Only the extension of the original name is used, and only its letters and digits.
            let suffix = String((request?["extension"] ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))
            do {
                current = try Job(connection: connection, kind: kind, fileExtension: suffix.isEmpty ? "bin" : suffix)
                log("job \(kind) .\(suffix)")
            } catch {
                refuse(connection, "No puedo guardar el archivo: \(error.localizedDescription)")
            }
        case .chunk:
            guard let job = current, job.connection === connection, let writer = job.writer else { return }
            // The throwing write: a full disk must fail the job, not crash the app.
            if #available(macOS 10.15.4, *) {
                do { try writer.write(contentsOf: payload) } catch { fail(job, "El disco del otro Mac está lleno") }
            } else {
                writer.write(payload)
            }
        case .end:
            guard let job = current, job.connection === connection, job.writer != nil else { return }
            job.writer?.closeFile()
            job.writer = nil
            run(job)
        default:
            break
        }
    }

    private func refuse(_ connection: NWConnection, _ reason: String) {
        log("job refused: \(reason)")
        connection.sendMessage(.failed, Data(reason.utf8))
    }

    private func fail(_ job: Job, _ reason: String) {
        refuse(job.connection, reason)
        finish(job)
    }

    /// The other side is gone: stop whatever it asked for.
    private func close(_ connection: NWConnection) {
        if let job = current, job.connection === connection { finish(job) }
        connection.cancel()
    }

    private func finish(_ job: Job) {
        guard current === job else { return }
        current = nil
        job.timer?.cancel()
        job.writer?.closeFile()
        if job.process?.isRunning == true { job.process?.terminate() }
        if let activity = job.activity { ProcessInfo.processInfo.endActivity(activity) }
        try? FileManager.default.removeItem(at: job.folder)
        log("job over")
    }

    private func run(_ job: Job) {
        job.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "running a job")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler {
            let status: [String: Any] = ["note": job.note, "fraction": job.fraction]
            job.connection.sendMessage(.progress, (try? JSONSerialization.data(withJSONObject: status)) ?? Data([0]))
        }
        timer.resume()
        job.timer = timer

        let folder = job.folder.path
        if job.kind == "video" {
            job.note = "Comprimiendo"
            tool(job, "ffmpeg", ["-y", "-nostdin", "-i", job.input.path, "-c:v", "libx264", "-preset", "veryfast",
                                 "-crf", "23", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k",
                                 "-movflags", "+faststart", "-progress", "pipe:1", "-nostats", folder + "/out.mp4"]) {
                self.deliver(job, [(" (comprimido).mp4", "out.mp4")])
            }
        } else {
            job.note = "Sacando el audio"
            tool(job, "ffmpeg", ["-y", "-nostdin", "-i", job.input.path, "-vn", "-ac", "1", "-ar", "16000",
                                 folder + "/audio.wav"]) {
                job.note = "Transcribiendo"
                job.fraction = 0
                self.tool(job, "whisper-cli", ["-m", self.tools + "/ggml-small.bin", "-l", "auto", "-t", "4",
                                               "-f", folder + "/audio.wav", "-otxt", "-osrt", "-of", folder + "/out", "-pp"]) {
                    self.deliver(job, [(".txt", "out.txt"), (".srt", "out.srt")])
                }
            }
        }
    }

    private func tool(_ job: Job, _ name: String, _ arguments: [String], then: @escaping () -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        process.arguments = ["-n", "10", tools + "/" + name] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.queue.async { self?.read(String(decoding: data, as: UTF8.self), of: job) }
        }
        process.terminationHandler = { [weak self] done in
            self?.queue.async {
                guard let self = self, self.current === job else { return }
                if done.terminationStatus == 0 { return then() }
                log("\(name) failed: \(job.lastLines.joined(separator: " | "))")
                self.fail(job, "No se ha podido procesar el archivo")
            }
        }
        do { try process.run() } catch { return fail(job, "No arranca \(name): \(error.localizedDescription)") }
        job.process = process
    }

    /// Progress comes from the tools themselves.
    private func read(_ text: String, of job: Job) {
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            if let found = line.range(of: "Duration: ") {
                let parts = line[found.upperBound...].prefix(11).split(separator: ":").compactMap { Double($0) }
                if parts.count == 3 { job.duration = parts[0] * 3600 + parts[1] * 60 + parts[2] }
            } else if line.hasPrefix("out_time_us="), job.duration > 0, let done = Double(line.dropFirst(12)) {
                job.fraction = min(1, done / 1_000_000 / job.duration)
            } else if let found = line.range(of: "progress = "), line.hasSuffix("%"),
                      let percent = Double(line[found.upperBound...].dropLast().trimmingCharacters(in: .whitespaces)) {
                job.fraction = percent / 100
            }
            job.lastLines = Array((job.lastLines + [String(line)]).suffix(4))
        }
    }

    private func deliver(_ job: Job, _ files: [(suffix: String, name: String)]) {
        guard current === job else { return }
        job.note = "Devolviendo"
        job.fraction = -1
        guard let file = files.first else {
            job.timer?.cancel()
            job.connection.sendMessage(.done, Data([0]))
            return finish(job)
        }
        let url = job.folder.appendingPathComponent(file.name)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else {
            return fail(job, "El resultado no se ha creado")
        }
        let header: [String: Any] = ["suffix": file.suffix, "size": size]
        job.connection.sendMessage(.result, (try? JSONSerialization.data(withJSONObject: header)) ?? Data([0]))
        job.connection.sendFile(url, progress: { _ in }) { [weak self] ok in
            guard let self = self else { return }
            if ok { self.deliver(job, Array(files.dropFirst())) } else { self.finish(job) }
        }
    }
}
