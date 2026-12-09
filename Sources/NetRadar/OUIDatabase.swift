import Foundation

/// MAC-előtag → gyártó, az IEEE nyilvános OUI listájából (oui.csv).
/// Az app csomagba épített példányt használja, vagy a frissebbet az Application Support mappából.
final class OUIDatabase: @unchecked Sendable {
    static let shared = OUIDatabase()
    static let sourceURL = URL(string: "https://standards-oui.ieee.org/oui/oui.csv")!

    private var table: [String: String] = [:]
    private let lock = NSLock()

    var count: Int { lock.withLock { table.count } }

    static var userFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetRadar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("oui.csv")
    }

    init() { reload() }

    func reload() {
        let candidates = [Self.userFile, Bundle.main.url(forResource: "oui", withExtension: "csv")].compactMap { $0 }
        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let parsed = Self.parse(text)
                if !parsed.isEmpty {
                    lock.withLock { table = parsed }
                    return
                }
            }
        }
    }

    func vendor(for mac: String) -> String? {
        let key = MAC.oui(mac)
        return lock.withLock { table[key] }
    }

    /// Letölti a friss listát az IEEE-től (nem küld semmilyen helyi adatot).
    func update() async throws {
        let (data, response) = try await URLSession.shared.data(from: Self.sourceURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000 else {
            throw URLError(.badServerResponse)
        }
        try data.write(to: Self.userFile, options: .atomic)
        reload()
    }

    static func parse(_ text: String) -> [String: String] {
        var dict: [String: String] = [:]
        dict.reserveCapacity(40_000)
        for line in text.split(whereSeparator: \.isNewline) {
            // Registry,Assignment,Organization Name,Organization Address
            var fields: [String] = []
            var cur = ""
            var inQuotes = false
            var it = line.makeIterator()
            while let c = it.next(), fields.count < 3 {
                if c == "\"" { inQuotes.toggle(); continue }
                if c == "," && !inQuotes { fields.append(cur); cur = ""; continue }
                cur.append(c)
            }
            if fields.count < 3 { fields.append(cur) }
            guard fields.count >= 3, fields[1].count == 6, fields[0] != "Registry" else { continue }
            dict[fields[1].uppercased()] = fields[2].trimmingCharacters(in: .whitespaces)
        }
        return dict
    }
}
