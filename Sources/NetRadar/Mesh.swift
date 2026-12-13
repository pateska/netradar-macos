import SwiftUI

// MARK: - Xiaomi Mesh állapot (csak olvasás)
//
// A router `misystem/topo_graph` válaszában a mesh node-ok a `leafs` listában jelennek meg
// (egymásba ágyazva is). A mezőnevek modellenként eltérnek, ezért óvatosan olvassuk őket.

struct MeshNode: Identifiable, Hashable {
    var name: String
    var ip: String?
    var mac: String?
    var hardware: String?
    var locale: String?
    var backhaul: String?        // emberi szöveg: vezetékes / vezeték nélküli / nyers érték
    var clients: Int?
    var id: String { mac ?? ip ?? name }

    static func parse(graph: [String: Any]) -> [MeshNode] {
        var out: [MeshNode] = []
        func walk(_ g: [String: Any]) {
            let kids = (g["leafs"] as? [[String: Any]] ?? []) + (g["leaf"] as? [[String: Any]] ?? [])
                + (g["nodes"] as? [[String: Any]] ?? [])
            for k in kids {
                out.append(node(k))
                walk(k)
            }
        }
        walk(graph)
        return out
    }

    private static func node(_ e: [String: Any]) -> MeshNode {
        var backhaul: String?
        for (k, v) in e {
            let key = k.lowercased()
            guard key.contains("backhaul") || key == "is_wired" || key == "wired" || key == "upstream" else { continue }
            backhaul = describe(key, v)
        }
        let mac = (e["mac"] as? String).map(MAC.normalize)
        return MeshNode(
            name: (e["name"] as? String) ?? (e["locale"] as? String) ?? (e["ip"] as? String) ?? tr("Mesh node"),
            ip: e["ip"] as? String, mac: mac, hardware: e["hardware"] as? String, locale: e["locale"] as? String,
            backhaul: backhaul, clients: JSONValue.double(e["onlines"]).map(Int.init))
    }

    private static func describe(_ key: String, _ v: Any) -> String {
        if key == "is_wired" || key == "wired" {
            return JSONValue.double(v) == 1 ? tr("vezetékes") : tr("vezeték nélküli")
        }
        let s = "\(v)".lowercased()
        if ["wire", "eth", "lan", "cable"].contains(where: s.contains) { return tr("vezetékes") }
        if ["wifi", "wireless", "wl", "5g", "2g", "radio"].contains(where: s.contains) { return tr("vezeték nélküli") }
        return "\(v)"
    }

    var subtitle: String {
        var p = [String]()
        if let backhaul { p.append(tr("backhaul: \(backhaul)")) }
        if let clients { p.append(tr("\(clients) eszköz")) }
        if let hardware { p.append(hardware) }
        return p.joined(separator: " · ")
    }
}

/// Sor(ok) a WiFi kártyán a mesh állapotról.
struct MeshRows: View {
    @EnvironmentObject var scanner: ScanEngine

    var body: some View {
        if scanner.meshNodes.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Theme.dim)
                Text(tr("Mesh")).font(.system(size: 12))
                Spacer()
                Text(tr("nincs csatlakoztatott node")).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
            }
            .help(tr("A router támogatja a Xiaomi Mesh-t. Ha hozzáadsz egy mesh node-ot, itt és a topológián is megjelenik."))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "point.3.filled.connected.trianglepath.dotted").foregroundStyle(Theme.cyan)
                    Text(tr("Mesh")).font(.system(size: 12))
                    Spacer()
                    Text(tr("\(scanner.meshNodes.count) node")).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                }
                ForEach(scanner.meshNodes) { n in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "wifi.router").foregroundStyle(Theme.cyan).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(n.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(([n.ip].compactMap { $0 } + [n.subtitle]).filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.system(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(2)
                        }
                    }
                    .padding(.leading, 4)
                }
            }
        }
    }
}
