import Foundation
import SwiftUI

// MARK: - JSON segédek (a router válaszai modellenként eltérnek, ezért rugalmasan keresünk)

enum JSONValue {
    static func double(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "dBm", with: "").replacingOccurrences(of: "dB", with: "")
                .trimmingCharacters(in: .whitespaces)
            return Double(t)
        default: return nil
        }
    }

    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s.isEmpty ? nil : s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    /// Minden levélérték "útvonal → érték" párként (pl. "wan.downspeed" → "12345").
    static func flatten(_ any: Any, prefix: String = "") -> [(path: String, value: String)] {
        var out: [(String, String)] = []
        if let d = any as? [String: Any] {
            for k in d.keys.sorted() where k != "code" {
                out += flatten(d[k]!, prefix: prefix.isEmpty ? k : "\(prefix).\(k)")
            }
        } else if let a = any as? [Any] {
            for (i, v) in a.enumerated() { out += flatten(v, prefix: "\(prefix)[\(i)]") }
        } else if let s = string(any) {
            out.append((prefix, s))
        }
        return out
    }

    /// Az első olyan levél, amelynek utolsó kulcsa (kisbetűsen) a listában van.
    static func find(_ flat: [(path: String, value: String)], _ keys: [String]) -> String? {
        for key in keys {
            for (p, v) in flat {
                let last = p.split(separator: ".").last.map { String($0).lowercased() } ?? ""
                let clean = last.replacingOccurrences(of: #"\[\d+\]"#, with: "", options: .regularExpression)
                if clean == key && !v.isEmpty && v != "-" && v.lowercased() != "null" { return v }
            }
        }
        return nil
    }
}

// MARK: - Mobil (5G/4G) kapcsolat — xqdtcustom/get_mobile_net_info

struct CellSignal {
    var rsrp: Double?
    var rsrq: Double?
    var snr: Double?
    var band: String?
    var pci: String?
    var cellID: String?

    var hasData: Bool { rsrp != nil || band != nil }

    /// 0–4 csík RSRP alapján.
    var bars: Int {
        guard let r = rsrp else { return 0 }
        switch r {
        case (-80)...: return 4
        case (-90)...: return 3
        case (-100)...: return 2
        case (-110)...: return 1
        default: return 0
        }
    }

    var quality: String {
        guard rsrp != nil else { return "–" }
        return [tr("Nagyon gyenge"), tr("Gyenge"), tr("Közepes"), tr("Jó"), tr("Kiváló")][bars]
    }

    var color: Color {
        switch bars {
        case 3, 4: return Theme.green
        case 2: return .yellow
        default: return Theme.orange
        }
    }
}

struct MobileInfo {
    var linkType: String?          // pl. "5G NSA"
    var operatorName: String?
    var level: Int?                // a router saját jelszintje
    var carrierAggregation: String? // pl. "B3+B7+B8+B1+n78"
    var downlinkBandwidths: String?
    var lte = CellSignal()
    var nr = CellSignal()          // 5G
    var wanIP: String?
    var roaming = false
    var raw: [(path: String, value: String)] = []

    init(net: [String: Any]?, sim: [String: Any]?) {
        raw = [net, sim].compactMap { $0 }.flatMap { JSONValue.flatten($0) }
        let i = net?["info"] as? [String: Any] ?? [:]
        func str(_ k: String) -> String? {
            JSONValue.string(i[k]).flatMap { $0 == "-" || $0.isEmpty ? nil : $0 }
        }
        func num(_ k: String) -> Double? { str(k).flatMap(JSONValue.double) }

        linkType = str("linktype")
        operatorName = str("operator").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "- ")) }
        level = num("level").map { Int($0) }
        carrierAggregation = str("freqband")
        downlinkBandwidths = str("dl_bw")
        roaming = (num("roam") ?? 0) != 0
        lte = CellSignal(rsrp: num("rsrp"), rsrq: num("rsrq"), snr: num("snr"),
                         band: str("cell_band"), pci: str("pci"), cellID: str("ci"))
        nr = CellSignal(rsrp: num("rsrp_5g"), rsrq: num("rsrq_5g"), snr: num("snr_5g"),
                        band: str("cell_band_5g"), pci: str("pci_5g"), cellID: str("ci_5g"))
        if let v4 = (net?["ipv4info"] as? [String: Any])?["ipv4"] as? [[String: Any]] {
            wanIP = JSONValue.string(v4.first?["ip"])
        }
    }

    var hasData: Bool { linkType != nil || lte.hasData || nr.hasData }
    /// A fő jel: 5G, ha van, különben 4G.
    var primary: CellSignal { nr.hasData ? nr : lte }

    /// Összes downlink sávszélesség MHz-ben (sávösszevonás).
    var totalBandwidthMHz: Int? {
        guard let s = downlinkBandwidths else { return nil }
        let sum = s.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.reduce(0, +)
        return sum > 0 ? sum : nil
    }
}

// MARK: - Router állapot — misystem/status

struct DeviceTotals {
    var download: Double?   // bájt, összesen
    var upload: Double?
    var maxDown: Double?    // bájt/s csúcs
    var maxUp: Double?
}

struct RouterStatus {
    var wanDown: Double?     // bájt/s
    var wanUp: Double?
    var wanMaxDown: Double?
    var wanMaxUp: Double?
    var wanTotalDown: Double? // bájt
    var wanTotalUp: Double?
    var cpuLoad: Double?
    var cpuCores: Int?
    var memUsage: Double?
    var memTotal: String?
    var uptime: Double?      // s
    var onlineCount: Int?
    var firmware: String?
    var devices: [String: DeviceTotals] = [:]   // MAC → összesítés

    init(_ json: [String: Any]) {
        let wan = json["wan"] as? [String: Any] ?? [:]
        wanDown = JSONValue.double(wan["downspeed"])
        wanUp = JSONValue.double(wan["upspeed"])
        wanMaxDown = JSONValue.double(wan["maxdownloadspeed"])
        wanMaxUp = JSONValue.double(wan["maxuploadspeed"])
        wanTotalDown = JSONValue.double(wan["download"])
        wanTotalUp = JSONValue.double(wan["upload"])
        let cpu = json["cpu"] as? [String: Any] ?? [:]
        cpuLoad = JSONValue.double(cpu["load"])
        cpuCores = JSONValue.double(cpu["core"]).map { Int($0) }
        let mem = json["mem"] as? [String: Any] ?? [:]
        memUsage = JSONValue.double(mem["usage"])
        memTotal = JSONValue.string(mem["total"])
        uptime = JSONValue.double(json["upTime"])
        onlineCount = JSONValue.double((json["count"] as? [String: Any])?["online"]).map { Int($0) }
        firmware = JSONValue.string((json["hardware"] as? [String: Any])?["version"])
        for d in json["dev"] as? [[String: Any]] ?? [] {
            guard let m = JSONValue.string(d["mac"]) else { continue }
            devices[MAC.normalize(m)] = DeviceTotals(
                download: JSONValue.double(d["download"]), upload: JSONValue.double(d["upload"]),
                maxDown: JSONValue.double(d["maxdownloadspeed"]), maxUp: JSONValue.double(d["maxuploadspeed"]))
        }
    }

    var cpuPercent: Double? { cpuLoad.map { $0 <= 1 ? $0 * 100 : $0 } }
    var memPercent: Double? { memUsage.map { $0 <= 1 ? $0 * 100 : $0 } }
}

extension Fmt {
    /// bájt/s → olvasható sebesség
    static func rate(_ bytesPerSec: Double?) -> String {
        guard let b = bytesPerSec else { return "–" }
        let mbit = b * 8 / 1_000_000
        if mbit >= 1 { return mbit < 10 ? String(format: "%.1f Mbit/s", mbit) : String(format: "%.0f Mbit/s", mbit) }
        let kbit = b * 8 / 1000
        return kbit < 1 ? "0" : String(format: "%.0f kbit/s", kbit)
    }

    static func bytes(_ b: Double?) -> String {
        guard let b else { return "–" }
        return ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)
    }

    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s > 0 else { return "–" }
        let d = Int(s) / 86400, h = Int(s) % 86400 / 3600, m = Int(s) % 3600 / 60
        if d > 0 { return tr("\(d) nap \(h) óra") }
        if h > 0 { return tr("\(h) óra \(m) perc") }
        return tr("\(max(m, 1)) perc")
    }
}
