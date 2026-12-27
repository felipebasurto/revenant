// Shared by both apps: encrypted TCP link and message framing.
// Message = [u32 length][u8 type][payload]. Integers are big-endian.
import Foundation
import Network
import QuartzCore
import Security

/// For prueba.sh: other ports, so that it can run next to the installed app, and no window, announcement or jobs.
let testing = CommandLine.arguments.contains("--prueba")
let linkPort: NWEndpoint.Port = testing ? 47810 : 47800
let linkService = "_revenant._tcp"   // how the MacBook finds old Macs on the network
// A killed or sleeping peer does not always close the connection, and TCP keepalive did not catch it.
let linkJobPort: NWEndpoint.Port = 47801     // files to process, apart from the screen
let linkQuickPort: NWEndpoint.Port = testing ? 47812 : 47802   // pointer and sound, so that they never queue behind a picture
let linkJobService = "_revenant-job._tcp"
let silenceLimit: CFTimeInterval = 5

enum MessageType: UInt8 {
    case video = 1  // sender -> receiver
    case ack = 2    // receiver -> sender: u32 sequence of a picture on its way to the screen, u32 microseconds of work it took
    case ping = 3   // sender -> receiver every second, echoed back; silence means the other Mac is gone
    case bye = 4    // sender -> receiver: quitting, take the window down now
    case cursor = 5 // sender -> receiver: u32 sequence, u8 visible, u16 x, u16 y; echoed back once drawn
    case cursorImage = 6  // sender -> receiver: u16 width, u16 height, u16 hotX, u16 hotY, PNG
    case hello = 7  // receiver -> sender on connect: u16 width, u16 height of its panel in pixels, u8 1 = takes patches, u8 1 = plays sound
    // Jobs, on their own connection:
    case job = 8        // sender -> receiver: JSON {kind, extension}; the file follows
    case chunk = 9      // a piece of a file, either direction
    case end = 10       // that file is complete
    case progress = 11  // receiver -> sender: JSON {note, fraction}; fraction < 0 when unknown
    case result = 12    // receiver -> sender: JSON {suffix, size}; the file follows
    case failed = 13    // receiver -> sender: why, as text
    case done = 14      // receiver -> sender: every result has been sent
    // The screen again:
    case patch = 15     // sender -> receiver: only the blocks that changed, see Patch.swift; acknowledged like video
    case refresh = 16   // receiver -> sender: a picture could not be used, send a whole one
    // Sound, along with the pointer:
    case sound = 17     // sender -> receiver: see SoundPlayer.swift; now and then echoed back, u32 number, u32 microseconds until it is heard
    case volume = 18    // sender -> receiver: u16 volume, u8 muted; anything shorter gives the old Mac its own back
}

func log(_ text: String) {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss.SSS"
    fputs("\(formatter.string(from: Date())) \(text)\n", stderr)
}

/// Both Macs hold the same random key; nobody else on the network can connect or read the screen.
/// `service` tells Wi-Fi which packets go first.
func linkParameters(_ service: NWParameters.ServiceClass = .interactiveVideo) -> NWParameters {
    // The iMac keeps it system-wide because the receiver also runs at the login screen.
    let paths = ["/Library/Application Support/imac-pantalla/key", NSHomeDirectory() + "/.imac-pantalla-key"]
    guard let key = paths.lazy.compactMap({ FileManager.default.contents(atPath: $0) }).first, key.count >= 32 else {
        log("missing key file")
        exit(1)
    }
    let tls = NWProtocolTLS.Options()
    let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
    let identity = Data("imac-pantalla".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions,
                                            secret as __DispatchData, identity as __DispatchData)
    sec_protocol_options_append_tls_ciphersuite(
        tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)

    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 2
    tcp.keepaliveInterval = 2
    tcp.keepaliveCount = 3
    tcp.connectionTimeout = 5
    tcp.disableAckStretching = true     // the sender speeds up sooner after a pause
    let parameters = NWParameters(tls: tls, tcp: tcp)
    parameters.serviceClass = service
    return parameters
}

extension Data {
    mutating func append(u16 value: UInt16) { var v = value.bigEndian; Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) } }
    mutating func append(u32 value: UInt32) { var v = value.bigEndian; Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) } }
    func u16(at offset: Int) -> UInt16 { (0..<2).reduce(0) { $0 << 8 | UInt16(self[startIndex + offset + $1]) } }
    func u32(at offset: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(self[startIndex + offset + $1]) } }
}

extension NWConnection {
    func sendMessage(_ type: MessageType, _ payload: Data, then: ((Bool) -> Void)? = nil) {
        var message = Data(capacity: payload.count + 5)
        message.append(u32: UInt32(payload.count + 1))
        message.append(type.rawValue)
        message.append(payload)
        send(content: message, completion: .contentProcessed { error in
            if let error = error { log("send failed: \(error)") }
            then?(error == nil)
        })
    }

    /// Streams a file as chunks, the next one only when the network took the last.
    func sendFile(_ url: URL, progress: @escaping (Int) -> Void, done: @escaping (Bool) -> Void) {
        guard let reader = try? FileHandle(forReadingFrom: url) else { return done(false) }
        var sent = 0
        func next() {
            let chunk = reader.readData(ofLength: 262_144)
            if chunk.isEmpty {
                reader.closeFile()
                return sendMessage(.end, Data([0]), then: done)
            }
            sendMessage(.chunk, chunk) { ok in
                guard ok else {
                    reader.closeFile()
                    return done(false)
                }
                sent += chunk.count
                progress(sent)
                next()
            }
        }
        next()
    }

    /// Calls `handler` for every message until the connection ends, then `ended` once.
    func readMessages(_ handler: @escaping (MessageType, Data) -> Void, ended: @escaping () -> Void) {
        receive(minimumIncompleteLength: 5, maximumLength: 5) { header, _, _, error in
            guard let header = header, header.count == 5, error == nil else { return ended() }
            let length = Int(header.u32(at: 0)) - 1
            guard length > 0, length < 16_000_000 else { return ended() }
            let type = MessageType(rawValue: header[header.startIndex + 4])
            self.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard let body = body, body.count == length, error == nil else { return ended() }
                if let type = type { handler(type, body) }      // a newer app may say things this one does not know
                self.readMessages(handler, ended: ended)
            }
        }
    }
}
