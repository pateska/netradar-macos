import SwiftUI

/// Fa-nézet: Internet → router → ágak (LAN a switchekkel, 2,4 GHz, 5 GHz, vendég).
/// A WiFi ágakat a router adja; a switcheket és a hozzájuk tett eszközöket te állítod a térképen.
struct TopologyView: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var topology: TopologyStore
    var onSelect: (NetworkDevice) -> Void
    var onEditNode: (InfraNode) -> Void

    static let columnWidth: CGFloat = 250
    static let spacing: CGFloat = 18

    struct Branch: Identifiable {
        var id: String
        var title: String
        var subtitle: String?
        var symbol: String
        var color: Color
        var devices: [NetworkDevice]
        var nodes: [InfraNode]       // csak a felső szintű csomópontok
    }

    private var online: [NetworkDevice] {
        scanner.devices.filter { $0.isOnline && !$0.isGateway }
            .sorted { $0.nameSort < $1.nameSort }
    }

    /// Melyik ágba tartozik egy felső szintű csomópont: ha egy WiFi-s eszközhöz van kötve (repeater), annak sávjába.
    private func connection(of node: InfraNode) -> ConnectionType {
        if let mac = node.linkedMAC, let d = scanner.devices.first(where: { $0.id == mac }), let c = d.connection { return c }
        return .wired
    }

    private var branches: [Branch] {
        let linked = Set(topology.nodes.compactMap(\.linkedMAC))
        let meshIPs = Set(scanner.meshNodes.compactMap(\.ip))
        let free = online.filter { topology.parent(of: $0) == nil && !linked.contains($0.id) && !meshIPs.contains($0.ip) }
        let topNodes = topology.nodes.filter { $0.parentID == nil }.sorted { $0.name < $1.name }
        var out: [Branch] = []

        let wiredDevs = free.filter { $0.connection == .wired }
        let wiredNodes = topNodes.filter { connection(of: $0) == .wired }
        let up = scanner.lanPorts.filter { $0 }.count
        if !wiredDevs.isEmpty || !wiredNodes.isEmpty || !scanner.lanPorts.isEmpty {
            out.append(Branch(id: "lan", title: tr("Vezetékes (LAN)"),
                              subtitle: scanner.lanPorts.isEmpty ? nil : tr("\(up)/\(scanner.lanPorts.count) port aktív"),
                              symbol: "cable.connector", color: Theme.blue, devices: wiredDevs, nodes: wiredNodes))
        }
        for c in [ConnectionType.ghz24, .ghz5, .ghz6, .guest] {
            let net = scanner.wifi.first { $0.connection == c }
            let devs = free.filter { $0.connection == c }
            let nodes = topNodes.filter { connection(of: $0) == c }
            guard !devs.isEmpty || !nodes.isEmpty || net?.enabled == true else { continue }
            var sub = net.map { [$0.ssid, $0.channel.map { tr("Ch \($0)") }, $0.bandwidth.map { tr("\($0) MHz") }]
                .compactMap { $0 }.joined(separator: " · ") }
            if net?.enabled == false { sub = (sub ?? "") + tr(" · kikapcsolva") }
            out.append(Branch(id: c.rawValue, title: c == .guest ? tr("Vendég WiFi") : tr("WiFi \(c.label)"), subtitle: sub,
                              symbol: "wifi", color: c.color, devices: devs, nodes: nodes))
        }
        for n in scanner.meshNodes {
            out.append(Branch(id: "mesh-\(n.id)", title: n.name, subtitle: ([tr("Mesh node")] + [n.subtitle]).filter { !$0.isEmpty }.joined(separator: " · "),
                              symbol: "point.3.filled.connected.trianglepath.dotted", color: Theme.cyan,
                              devices: online.filter { $0.ip == n.ip }, nodes: []))
        }
        let unknown = free.filter { $0.connection == nil }
        if !unknown.isEmpty {
            out.append(Branch(id: "unknown", title: tr("Ismeretlen kapcsolat"),
                              subtitle: { if case .connected = scanner.routerState { return true }; return false }() ? tr("a router nem listázza") : tr("jelentkezz be a routerbe"),
                              symbol: "questionmark.circle", color: Theme.dim, devices: unknown, nodes: []))
        }
        return out
    }

    var body: some View {
        let br = branches
        GeometryReader { geo in
        ScrollView([.horizontal, .vertical]) {
            VStack(spacing: 0) {
                internetNode
                vLine(26)
                routerNode
                vLine(22)
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(Array(br.enumerated()), id: \.element.id) { i, b in
                        column(b, first: i == 0, last: i == br.count - 1)
                    }
                }
            }
            .padding(.vertical, 20)
            .padding(.horizontal, 12)
            .frame(minWidth: geo.size.width, alignment: .top)
        }
        .scrollIndicators(.visible)
        }
    }

    // MARK: csúcsok

    private var internetNode: some View {
        HStack(spacing: 10) {
            Image(systemName: "globe").font(.system(size: 18)).foregroundStyle(Theme.cyan)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Internet")).font(.system(size: 14, weight: .bold))
                Text(internetSubtitle).font(.system(size: 11)).foregroundStyle(Theme.dim).monospacedDigit()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.cyan.opacity(0.5)))
    }

    private var internetSubtitle: String {
        var p: [String] = []
        if let m = scanner.mobile {
            p.append([m.linkType, m.operatorName].compactMap { $0 }.joined(separator: " · "))
        }
        if let s = scanner.routerStatus, let d = s.wanDown, let u = s.wanUp {
            p.append("↓ \(Fmt.rate(d))  ↑ \(Fmt.rate(u))")
        }
        return p.isEmpty ? "WAN" : p.joined(separator: "   ")
    }

    private var routerNode: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.green.opacity(0.15))
                Circle().stroke(Theme.green, lineWidth: 2)
                Image(systemName: "wifi.router.fill").font(.system(size: 20)).foregroundStyle(Theme.green)
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(scanner.routerModel ?? tr("Router")).font(.system(size: 15, weight: .bold))
                Text([scanner.info?.gateway, scanner.routerHardware].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.dim)
                Text(tr("\(online.count) eszköz online")).font(.system(size: 11)).foregroundStyle(Theme.green)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.green.opacity(0.6)))
    }

    // MARK: ágak

    private func column(_ b: Branch, first: Bool, last: Bool) -> some View {
        VStack(spacing: 0) {
            // vízszintes gyűjtővonal: oszloponként a saját szakasza
            HStack(spacing: 0) {
                Rectangle().fill(first ? .clear : Theme.stroke).frame(height: 1.5)
                Rectangle().fill(last ? .clear : Theme.stroke).frame(height: 1.5)
            }
            .padding(.horizontal, -Self.spacing / 2)
            vLine(16, color: b.color.opacity(0.7))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: b.symbol).foregroundStyle(b.color)
                    Text(b.title).font(.system(size: 13, weight: .bold))
                    Spacer()
                    Text("\(b.devices.count + b.nodes.reduce(0) { $0 + count(under: $1) })")
                        .font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(b.color)
                }
                if let s = b.subtitle, !s.isEmpty {
                    Text(s).font(.system(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(2)
                }
            }
            .padding(12)
            .background(b.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(b.color.opacity(0.5)))

            VStack(alignment: .leading, spacing: 6) {
                ForEach(b.nodes) { NodeBranch(node: $0, depth: 0, onSelect: onSelect, onEditNode: onEditNode) }
                ForEach(b.devices) { d in TreeDeviceRow(device: d).onTapGesture { onSelect(d) } }
            }
            .padding(.top, 8)
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                if !b.devices.isEmpty || !b.nodes.isEmpty {
                    Rectangle().fill(b.color.opacity(0.35)).frame(width: 1.5).padding(.bottom, 14)
                }
            }
        }
        .frame(width: Self.columnWidth)
    }

    private func count(under node: InfraNode) -> Int {
        let ids = topology.descendants(of: node.id)
        return online.filter { topology.parent(of: $0).map(ids.contains) == true }.count
    }

    private func vLine(_ h: CGFloat, color: Color = Theme.stroke) -> some View {
        Rectangle().fill(color).frame(width: 1.5, height: h)
    }
}

/// Egy switch/AP és az alá tartozó eszközök, rekurzívan.
private struct NodeBranch: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var topology: TopologyStore
    let node: InfraNode
    let depth: Int
    var onSelect: (NetworkDevice) -> Void
    var onEditNode: (InfraNode) -> Void

    var body: some View {
        let devs = scanner.devices.filter { $0.isOnline && topology.parent(of: $0) == node.id }
            .sorted { $0.nameSort < $1.nameSort }
        let children = topology.nodes.filter { $0.parentID == node.id }.sorted { $0.name < $1.name }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: node.kind.symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(node.kind.color)
                    .frame(width: 24, height: 24)
                    .background(node.kind.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(tr("\(node.kind.label) · \(devs.count) eszköz")).font(.system(size: 10)).foregroundStyle(Theme.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(node.kind.color.opacity(0.45)))
            .contentShape(Rectangle())
            .onTapGesture { onEditNode(node) }
            .help(tr("Kattints a szerkesztéshez"))

            VStack(alignment: .leading, spacing: 6) {
                ForEach(children) { NodeBranch(node: $0, depth: depth + 1, onSelect: onSelect, onEditNode: onEditNode) }
                ForEach(devs) { d in TreeDeviceRow(device: d).onTapGesture { onSelect(d) } }
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                if !devs.isEmpty || !children.isEmpty {
                    Rectangle().fill(node.kind.color.opacity(0.35)).frame(width: 1.5).padding(.bottom, 12)
                }
            }
        }
    }
}

struct TreeDeviceRow: View {
    let device: NetworkDevice
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: device.kind.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.accent(device))
                .frame(width: 22, height: 22)
                .overlay(Circle().stroke(Theme.accent(device).opacity(0.6), lineWidth: 1))
            VStack(alignment: .leading, spacing: 1) {
                Text(device.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(sub).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(device.trafficTotal >= 5_000 ? Theme.cyan : Theme.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(hover ? Color.white.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var sub: String {
        if device.trafficTotal >= 5_000 {
            return "↓\(Fmt.rate(device.routerDown ?? 0)) ↑\(Fmt.rate(device.routerUp ?? 0))"
        }
        return device.ip
    }
}
