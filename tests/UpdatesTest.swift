// swiftc Updates.swift tests/UpdatesTest.swift -o /tmp/revenant-updates && /tmp/revenant-updates
import Foundation

@main struct UpdatesTest {
    static func main() async throws {
        for (current, tag, expected) in [
            ("1.0", "v1.1", "1.1"), ("1.1", "v1.1.0", nil), ("1.1", "1.1.2", "1.1.2"),
            ("1.10", "v1.9", nil), ("1.9", "v1.10", "1.10"), ("2.0", "v1.99", nil)
        ] {
            let data = Data("{\"tag_name\":\"\(tag)\"}".utf8)
            let result = try Updates.available(in: data, current: current)
            precondition(result == expected)
        }
        for tag in ["v1..2", "v1.2-beta", "9", "", "2.0.0.4", "v+2.0"] {
            do {
                _ = try Updates.available(in: Data("{\"tag_name\":\"\(tag)\"}".utf8), current: "1.1")
                fatalError("accepted malformed tag")
            } catch {}
        }
        print("12 version checks passed")
        if CommandLine.arguments.contains("--live") {
            let latest: String? = try await withCheckedThrowingContinuation { continuation in
                Updates.check(current: "0.0") { continuation.resume(with: $0) }
            }
            print("GitHub:", latest ?? "none")
        }
    }
}
