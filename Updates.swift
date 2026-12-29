import Foundation

/// Only called on request. Open a known GitHub page, never a URL supplied by the response.
enum Updates {
    private static let endpoint = URL(string: "https://api.github.com/repos/felipebasurto/revenant/releases/latest")!
    static let releases = URL(string: "https://github.com/felipebasurto/revenant/releases/latest")!
    private struct Release: Decodable { let tag_name: String }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { throw URLError(.cannotParseResponse) }
        let numbers = try parts.map { part -> Int in
            guard part.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(part) else {
                throw URLError(.cannotParseResponse)
            }
            return value
        }
        return numbers.count == 2 ? numbers + [0] : numbers
    }

    static func available(in data: Data, current: String) throws -> String? {
        let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return try components(current).lexicographicallyPrecedes(components(latest)) ? latest : nil
    }

    // URLSession's async API and the Swift concurrency runtime aren't built into Catalina.
    static func check(current: String, completion: @escaping (Result<String?, Error>) -> Void) {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Revenant", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { data, response, error in
            let result = Result<String?, Error> {
                if let error { throw error }
                guard (response as? HTTPURLResponse)?.statusCode == 200, let data else {
                    throw URLError(.badServerResponse)
                }
                return try available(in: data, current: current)
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
        session.finishTasksAndInvalidate()
    }
}
