import Foundation
import CryptoKit
import Security
import CoreWLAN
import SwiftUI

// MARK: - Kapcsolat típusa

enum ConnectionType: String, Codable {
    case wired, ghz24, ghz5, ghz6, guest

    var label: String {
        switch self {
        case .wired: return tr("Vezetékes")
        case .ghz24: return tr("2,4 GHz")
        case .ghz5: return tr("5 GHz")
        case .ghz6: return tr("6 GHz")
        case .guest: return tr("Vendég WiFi")
        }
    }

    var short: String {
        switch self {
        case .wired: return "LAN"
        case .ghz24: return "2.4G"
        case .ghz5: return "5G"
        case .ghz6: return "6G"
        case .guest: return "VEND"
        }
    }

    var symbol: String { self == .wired ? "cable.connector" : "wifi" }

    var color: Color {
        switch self {
        case .wired: return Theme.blue
        case .ghz24: return Theme.orange
        case .ghz5: return Theme.green
        case .ghz6: return Theme.cyan
        case .guest: return .purple
        }
    }

    /// Ennek a Macnek a jelenlegi WiFi sávja (CoreWLAN).
    static func currentMac(interface: String) -> ConnectionType? {
        guard let iface = CWWiFiClient.shared().interface(withName: interface) ?? CWWiFiClient.shared().interface(),
              iface.interfaceName == interface else {
            return interface.hasPrefix("en") ? .wired : nil
        }
        guard let ch = iface.wlanChannel() else { return nil }
        switch ch.channelBand {
        case .band2GHz: return .ghz24
        case .band5GHz: return .ghz5
        case .band6GHz: return .ghz6
        default: return nil
        }
    }
}

// MARK: - Router adatai

struct RouterDeviceInfo {
    var mac: String
    var name: String?
    var connection: ConnectionType?
    var ip: String?
    var down: Double?        // bájt/s
    var up: Double?          // bájt/s
    var onlineSeconds: Int?
}

/// Xiaomi / MiWiFi alapú routerek (pl. Magenta 5G Box) helyi API-ja.
/// A jelszó a macOS Kulcskarikában van, a router felé csak a hash-elt változat megy.
actor XiaomiRouter {
    let host: String
    private var token: String?

    init(host: String) { self.host = host }

    struct Info: Decodable {
        var displayName: String?
        var newEncryptMode: Int?
        var routername: String?
    }

    enum RouterError: LocalizedError {
        case notXiaomi, badPassword(String), http(Int), noPassword, rejected(String)
        var errorDescription: String? {
            switch self {
            case .notXiaomi: return tr("A router nem Xiaomi/MiWiFi alapú, vagy nem érhető el.")
            case .badPassword(let m): return m
            case .http(let c): return tr("A router hibát adott (\(c)).")
            case .noPassword: return tr("Nincs bejelentkezve a routerbe.")
            case .rejected(let m): return m
            }
        }
    }

    static func probe(host: String) async -> Info? {
        guard let url = URL(string: "http://\(host)/cgi-bin/luci/api/xqsystem/init_info"),
              let (data, _) = try? await session.data(from: url) else { return nil }
        return try? JSONDecoder().decode(Info.self, from: data)
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30   // hívásonként rövidebbre állítjuk
        return URLSession(configuration: c)
    }()

    private static let key = "a2ffa5c9be07488bbb04a3a47d3c5f6a"

    private static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private static func sha256(_ s: String) -> String { hex(SHA256.hash(data: Data(s.utf8))) }
    private static func sha1(_ s: String) -> String { hex(Insecure.SHA1.hash(data: Data(s.utf8))) }

    func login(password: String, ownMAC: String) async throws {
        guard let info = await Self.probe(host: host) else { throw RouterError.notXiaomi }
        let nonce = "0_\(ownMAC)_\(Int(Date().timeIntervalSince1970))_\(Int.random(in: 0..<10000))"
        let hashed = info.newEncryptMode == 1
            ? Self.sha256(nonce + Self.sha256(password + Self.key))
            : Self.sha1(nonce + Self.sha1(password + Self.key))

        var req = URLRequest(url: URL(string: "http://\(host)/cgi-bin/luci/api/xqsystem/login")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [
            .init(name: "username", value: "admin"), .init(name: "password", value: hashed),
            .init(name: "logtype", value: "2"), .init(name: "nonce", value: nonce),
        ]
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)
        let (data, _) = try await Self.session.data(for: req)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard (json["code"] as? Int) == 0, let t = json["token"] as? String else {
            // csak akkor „rossz jelszó”, ha a router ezt egyértelműen jelzi (401 / hátralévő próbálkozások);
            // egyéb hiba (pl. épp induló router) nem törli az elmentett jelszót
            let code = json["code"] as? Int
            if code == 401 || json["remain_count"] != nil {
                let remain = json["remain_count"].map { tr(" Még \($0) próbálkozás maradt.") } ?? ""
                throw RouterError.badPassword(tr("Hibás router-jelszó.\(remain)"))
            }
            throw RouterError.rejected(tr("A router most nem fogadja a bejelentkezést\(code.map { " (\($0))" } ?? ""). Később újrapróbálom."))
        }
        token = t
    }

    var isLoggedIn: Bool { token != nil }

    /// Eszközlista a routerből, kapcsolat típussal.
    /// Tetszőleges API végpont lekérése (pl. "misystem/status"). A nyers választ elmenti hibakereséshez.
    func get(_ path: String, timeout: TimeInterval = 6) async throws -> [String: Any] {
        guard let token else { throw RouterError.noPassword }
        var req = URLRequest(url: URL(string: "http://\(host)/cgi-bin/luci/;stok=\(token)/api/\(path)")!)
        req.timeoutInterval = timeout
        let (data, resp) = try await Self.session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            if code == 401 || code == 403 { self.token = nil }   // 404 = csak nincs ilyen végpont
            throw RouterError.http(code)
        }
        // hibakereséshez elmentjük, de a WiFi jelszavakat tartalmazó válaszokat nem
        if !path.contains("wifi"), !path.contains("msg"), !path.contains("sms") {
            let name = path.replacingOccurrences(of: "/", with: "-")
            try? data.write(to: Self.debugDir.appendingPathComponent("router-\(name).json"))
        }
        let json = try Self.parseLenient(data)
        if let c = json["code"] as? Int, c == 401 { self.token = nil; throw RouterError.http(c) }
        return json
    }

    /// Csak olvasó felderítés: GET, a választ jelszavak nélkül menti a probe/ mappába.
    func probe(_ path: String, query: String = "") async -> (status: Int, code: Int?) {
        guard let token, let url = URL(string: "http://\(host)/cgi-bin/luci/;stok=\(token)/api/\(path)\(query)") else { return (0, nil) }
        guard let (data, resp) = try? await Self.session.data(from: url) else { return (-1, nil) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let obj = try? JSONSerialization.jsonObject(with: data) else { return (status, nil) }
        func mask(_ v: Any, key: String = "") -> Any {
            let k = key.lowercased()
            if ["pass", "pwd", "psk", "secret", "key", "token", "pin", "puk"].contains(where: k.contains), !(v is [Any]), !(v is [String: Any]) {
                return "***"
            }
            if let d = v as? [String: Any] { return d.reduce(into: [String: Any]()) { $0[$1.key] = mask($1.value, key: $1.key) } }
            if let a = v as? [Any] { return a.map { mask($0, key: key) } }
            return v
        }
        let dir = Self.debugDir.appendingPathComponent("probe")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let out = try? JSONSerialization.data(withJSONObject: mask(obj), options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: dir.appendingPathComponent(path.replacingOccurrences(of: "/", with: "-") + ".json"))
        }
        return (status, (obj as? [String: Any])?["code"] as? Int)
    }

    /// Módosító GET hívás (a router felülete néhány kapcsolót így állít, pl. upnp_switch, dmz_off).
    func action(_ path: String, query: [(String, String)] = []) async throws -> [String: Any] {
        guard let token else { throw RouterError.noPassword }
        var comps = URLComponents(string: "http://\(host)/cgi-bin/luci/;stok=\(token)/api/\(path)")!
        if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 25
        let (data, resp) = try await Self.session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            if code == 401 || code == 403 { self.token = nil }
            throw RouterError.http(code)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if let c = json["code"] as? Int, c != 0 {
            if c == 401 { self.token = nil }
            throw RouterError.rejected((json["msg"] as? String).map { tr("A router elutasította: \($0)") } ?? tr("A router hibát adott (\(c))."))
        }
        return json
    }

    /// Beállítás módosítása (POST, form-urlencoded). Csak a felhasználó megerősítése után hívjuk.
    func post(_ path: String, form: [(String, String)]) async throws -> [String: Any] {
        guard let token else { throw RouterError.noPassword }
        var req = URLRequest(url: URL(string: "http://\(host)/cgi-bin/luci/;stok=\(token)/api/\(path)")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        req.httpBody = form.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await Self.session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            if code == 401 || code == 403 { self.token = nil }
            throw RouterError.http(code)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if let c = json["code"] as? Int, c != 0 {
            if c == 401 { self.token = nil }
            throw RouterError.rejected((json["msg"] as? String).map { tr("A router elutasította: \($0)") } ?? tr("A router hibát adott (\(c))."))
        }
        return json
    }

    /// Eszközlista a routerből, kapcsolat típussal és forgalommal.
    func deviceList() async throws -> [RouterDeviceInfo] {
        let json = try await get("misystem/devicelist")
        if let c = json["code"] as? Int, c != 0 { self.token = nil; throw RouterError.http(c) }
        let list = json["list"] as? [[String: Any]] ?? []
        return list.compactMap(Self.parse)
    }

    /// Nem kritikus lekérés: hiba esetén nil (pl. a végpont nem létezik ezen a modellen).
    func tryGet(_ path: String, timeout: TimeInterval = 6) async -> [String: Any]? {
        guard let j = try? await get(path, timeout: timeout) else { return nil }
        if let c = j["code"] as? Int, c != 0 { return nil }
        return j
    }

    /// JSON beolvasás; ha a router nem érvényes UTF-8-at küld (pl. SMS-szöveg), más kódolással próbáljuk.
    static func parseLenient(_ data: Data) throws -> [String: Any] {
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return j }
        // a router UTF-8-at küld, de pl. SMS-feladó nevében lehet egy-egy hibás bájt: csak azokat cseréljük ki
        let repaired = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{FFFD}", with: "")
        return try JSONSerialization.jsonObject(with: Data(repaired.utf8)) as? [String: Any] ?? [:]
    }

    static var debugDir: URL { OUIDatabase.userFile.deletingLastPathComponent() }


    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let s = v as? String { return Int(s) }
        return nil
    }

    static func parse(_ e: [String: Any]) -> RouterDeviceInfo? {
        guard let rawMac = e["mac"] as? String else { return nil }
        let mac = MAC.normalize(rawMac)
        let name = (e["name"] as? String) ?? (e["oname"] as? String)
        var ip: String?
        if let ips = e["ip"] as? [[String: Any]] { ip = ips.first?["ip"] as? String } else { ip = e["ip"] as? String }

        // MiWiFi: type 0 = vezetékes, 1 = 2,4 GHz, 2 = 5 GHz, 3 = vendég (egyes modelleken 6 = 5G-2 / 6 GHz)
        var conn: ConnectionType?
        switch int(e["type"]) {
        case 0: conn = .wired
        case 1: conn = .ghz24
        case 2: conn = .ghz5
        case 3: conn = .guest
        case 6: conn = .ghz6
        default: conn = nil
        }
        let stats = (e["statistics"] as? [String: Any]) ?? ((e["ip"] as? [[String: Any]])?.first ?? [:])
        return RouterDeviceInfo(
            mac: mac, name: name, connection: conn, ip: ip,
            down: JSONValue.double(stats["downspeed"]), up: JSONValue.double(stats["upspeed"]),
            onlineSeconds: JSONValue.double(stats["online"]).map { Int($0) })
    }
}

// MARK: - Kulcskarika

enum Keychain {
    private static let service = "local.netradar.router"

    static func save(_ password: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func delete(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
