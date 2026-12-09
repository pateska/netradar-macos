import Foundation

// MARK: - Eszköz

struct NetworkDevice: Identifiable, Hashable {
    var id: String { mac.isEmpty ? ip : mac }

    var ip: String
    var mac: String
    var interface: String
    var vendor: String?
    var hostname: String?
    var mdnsName: String?
    var netbiosName: String?
    var routerName: String?
    var connection: ConnectionType?
    var routerDown: Double?      // bájt/s, a router szerint
    var routerUp: Double?
    var onlineSeconds: Int?
    var totalDown: Double?       // bájt, a router szerint (amióta kapcsolódik)
    var totalUp: Double?
    var maxDown: Double?         // bájt/s csúcs
    var latencyMs: Double?
    var isGateway = false
    var isSelf = false
    var isOnline = true
    var firstSeen: Date
    var lastSeen: Date
    var customName: String?

    var isRandomMAC: Bool { MAC.isLocallyAdministered(mac) }
    var isNew: Bool {
        !isSelf && firstSeen > SystemInfo.firstRun.addingTimeInterval(300) && Date().timeIntervalSince(firstSeen) < 24 * 3600
    }

    var resolvedName: String? {
        for n in [routerName, mdnsName, netbiosName, hostname] {
            if let c = NameCleaner.clean(n) { return c }
        }
        return nil
    }

    var displayName: String {
        if let c = customName, !c.isEmpty { return c }
        if isSelf { return SystemInfo.computerName }
        if let r = resolvedName { return r }
        if isGateway { return tr("Router") }
        if let v = vendorShort { return tr("\(v) eszköz") }
        return mac.isEmpty ? ip : mac.uppercased()
    }

    var vendorShort: String? { vendor.map(VendorName.short) }
    var vendorText: String { vendor ?? (isRandomMAC ? tr("Privát (véletlen) MAC") : tr("Ismeretlen")) }
    var latencySort: Double { latencyMs ?? .infinity }
    var ipSortKey: UInt32 { IPv4.parse(ip) ?? 0 }
    var nameSort: String { displayName.lowercased() }
    var downSort: Double { routerDown ?? -1 }
    var upSort: Double { routerUp ?? -1 }
    var onlineSort: Int { isOnline ? 0 : 1 }
    var connectionSort: String { connection?.label ?? "~" }
    var totalDownSort: Double { totalDown ?? -1 }
    var trafficTotal: Double { (routerDown ?? 0) + (routerUp ?? 0) }
    var lastSeenSort: Date { lastSeen }

    /// Kézzel választott típus (felülírja a felismerést).
    var customKind: DeviceKind?
    var kind: DeviceKind { customKind ?? DeviceKind.guess(self) }
}

struct KnownDevice: Codable {
    var mac: String
    var lastIP: String
    var customName: String?
    var firstSeen: Date
    var lastSeen: Date
    var hostname: String?
    var mdnsName: String?
    var netbiosName: String?
    var routerName: String?
    var vendor: String?
    var customKind: DeviceKind?
}

struct InterfaceInfo: Equatable {
    var name: String
    var ip: String
    var netmask: String
    var mac: String
    var gateway: String?

    var prefixLength: Int {
        guard let m = IPv4.parse(netmask) else { return 24 }
        return m.nonzeroBitCount
    }
    var cidr: String {
        guard let i = IPv4.parse(ip), let m = IPv4.parse(netmask) else { return ip }
        return "\(IPv4.format(i & m))/\(prefixLength)"
    }
}

// MARK: - Segédek

enum MAC {
    static func normalize(_ raw: String) -> String {
        raw.lowercased().split(separator: ":").map { $0.count == 1 ? "0\($0)" : String($0) }.joined(separator: ":")
    }

    /// A második legkisebb helyiértékű bit az első oktettben: lokálisan kiosztott (pl. iOS/Android privát cím).
    static func isLocallyAdministered(_ mac: String) -> Bool {
        guard let first = mac.split(separator: ":").first, let b = UInt8(first, radix: 16) else { return false }
        return b & 0x02 != 0
    }

    static func oui(_ mac: String) -> String {
        mac.replacingOccurrences(of: ":", with: "").uppercased().prefix(6).description
    }
}

enum IPv4 {
    static func parse(_ s: String) -> UInt32? {
        let p = s.split(separator: ".").compactMap { UInt32($0) }
        guard p.count == 4, p.allSatisfy({ $0 < 256 }) else { return nil }
        return p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]
    }

    static func format(_ v: UInt32) -> String {
        "\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
    }
}

enum NameCleaner {
    static func clean(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasSuffix(".") { s.removeLast() }
        for suffix in [".local", ".lan", ".home", ".localdomain", ".router", ".domain"] where s.lowercased().hasSuffix(suffix) {
            s.removeLast(suffix.count)
        }
        if s.hasSuffix("in-addr.arpa") || s.isEmpty { return nil }
        if IPv4.parse(s) != nil { return nil }
        return s
    }
}

enum VendorName {
    static func short(_ v: String) -> String {
        var s = v
        for cut in [",", " Inc", " Corporation", " Corp", " Co.", " Co ", " Ltd", " Technolog", " Tech.", " Tech ", " Electronics", " Communication", " GmbH", " LLC", " S.A", " AB"] {
            if let r = s.range(of: cut) { s = String(s[..<r.lowerBound]) }
        }
        return s.trimmingCharacters(in: .whitespaces).isEmpty ? v : s.trimmingCharacters(in: .whitespaces)
    }
}

enum SystemInfo {
    static let computerName: String = Host.current().localizedName ?? tr("Ez a Mac")
}

extension SystemInfo {
    /// Az első indítás ideje: az ekkor talált eszközök nem számítanak "új"-nak.
    static let firstRun: Date = {
        let key = "firstRunDate"
        if let d = UserDefaults.standard.object(forKey: key) as? Date { return d }
        let now = Date()
        UserDefaults.standard.set(now, forKey: key)
        return now
    }()
}
