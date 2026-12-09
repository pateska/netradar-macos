import SwiftUI

/// Egy csomópont a térképen: a router (id == nil) vagy egy saját switch/AP.
private struct Hub: Identifiable {
    let node: InfraNode?
    let depth: Int
    var devices: [NetworkDevice]
    var id: String { node?.id.uuidString ?? "router" }
    var color: Color { node?.kind.color ?? Theme.green }
}

private struct Slot: Identifiable {
    let device: NetworkDevice
    let point: CGPoint
    let anchor: CGPoint
    let hubPoint: CGPoint
    let left: Bool
    let color: Color
    var traffic: Double { device.trafficTotal }
    var id: String { device.id }
}

private struct HubPlace: Identifiable {
    let hub: Hub
    let center: CGPoint
    let parentCenter: CGPoint?
    var id: String { hub.id }
}

struct NetworkMapView: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var topology: TopologyStore
    var onSelect: (NetworkDevice) -> Void
    var onEditNode: (InfraNode) -> Void
    var onShowAll: () -> Void

    @State private var dropTarget: String?

    private let rowH: CGFloat = 56
    private let pillH: CGFloat = 48
    private let topArea: CGFloat = 100

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let pillW = min(270, max(190, (width - 300) / 2 - 30))
            let (places, slots, contentH) = layout(width: width, minHeight: geo.size.height, pillW: pillW)
            let internet = CGPoint(x: width / 2, y: 44)

            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    TimelineView(.animation) { tl in
                        Canvas { ctx, _ in
                            let phase = CGFloat(tl.date.timeIntervalSinceReferenceDate * 22)
                            if let router = places.first {
                                drawTrunk(ctx, from: CGPoint(x: internet.x, y: internet.y + 30),
                                          to: CGPoint(x: router.center.x, y: router.center.y - 46),
                                          color: Theme.blue, phase: phase, bend: 0)
                            }
                            for p in places.dropFirst() {
                                guard let pc = p.parentCenter else { continue }
                                drawTrunk(ctx, from: CGPoint(x: pc.x, y: pc.y + 46),
                                          to: CGPoint(x: p.center.x, y: p.center.y - 40),
                                          color: p.hub.color, phase: phase, bend: CGFloat(p.hub.depth - 1) * 70)
                            }
                            for s in slots { drawLink(ctx, slot: s, phase: phase) }
                        }
                    }
                    .frame(width: width, height: contentH)

                    internetNode.position(internet)
                    if let info = scanner.info {
                        Text(tr("Internet · \(scanner.routerModel ?? tr("átjáró \(info.gateway ?? "?")"))"))
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.5), in: Capsule())
                            .overlay(Capsule().stroke(Theme.stroke))
                            .fixedSize()
                            .position(x: internet.x + 60, y: internet.y)
                            .offset(x: 100)
                    }

                    ForEach(places) { p in
                        hubView(p.hub)
                            .position(p.center)
                    }

                    ForEach(slots) { s in
                        DevicePill(device: s.device, place: placeName(for: s.device))
                            .frame(width: pillW, height: pillH)
                            .onTapGesture { onSelect(s.device) }
                            .draggable(s.device.id) {
                                DevicePill(device: s.device, place: nil)
                                    .frame(width: pillW, height: pillH)
                            }
                            .contextMenu { moveMenu(for: s.device) }
                            .position(s.point)
                    }

                    if scanner.online.isEmpty && scanner.isScanning {
                        Text(tr("Eszközök keresése…"))
                            .foregroundStyle(Theme.dim)
                            .position(x: width / 2, y: (places.first?.center.y ?? 300) + 130)
                    }
                }
                .frame(width: width, height: contentH)
            }
            .scrollIndicators(.automatic)
        }
    }

    // MARK: Elrendezés

    private func buildHubs() -> [Hub] {
        let linked = Set(topology.nodes.compactMap(\.linkedMAC))
        let devices = scanner.online
            .filter { !$0.isGateway && !linked.contains($0.id) }
            .sorted { a, b in
                if a.isSelf != b.isSelf { return a.isSelf }
                let an = a.customName != nil || a.resolvedName != nil
                let bn = b.customName != nil || b.resolvedName != nil
                if an != bn { return an }
                return a.ipSortKey < b.ipSortKey
            }
        var hubs = [Hub(node: nil, depth: 0, devices: [])]
        hubs += topology.ordered.map { Hub(node: $0.node, depth: $0.depth, devices: []) }
        for d in devices {
            let parent = topology.parent(of: d)
            let i = hubs.firstIndex { $0.node?.id == parent } ?? 0
            hubs[i].devices.append(d)
        }
        return hubs
    }

    private func layout(width: CGFloat, minHeight: CGFloat, pillW: CGFloat) -> ([HubPlace], [Slot], CGFloat) {
        let hubs = buildHubs()
        var bandHeights = hubs.enumerated().map { i, h -> CGFloat in
            let rows = CGFloat((h.devices.count + 1) / 2)
            return max(i == 0 ? 230 : 180, rows * rowH + 50)
        }
        let total = topArea + bandHeights.reduce(0, +) + 70
        if total < minHeight { bandHeights[0] += minHeight - total }   // a router kapja a maradék helyet
        let contentH = max(minHeight, total)

        let cx = width / 2
        let leftX = pillW / 2 + 8, rightX = width - pillW / 2 - 8
        var places: [HubPlace] = []
        var slots: [Slot] = []
        var top = topArea
        var centers: [String: CGPoint] = [:]

        for (i, hub) in hubs.enumerated() {
            let bandH = bandHeights[i]
            let center = CGPoint(x: cx, y: top + bandH / 2 - (i == 0 ? 20 : 0))
            centers[hub.id] = center
            let parentKey = hub.node.map { $0.parentID?.uuidString ?? "router" }
            places.append(HubPlace(hub: hub, center: center, parentCenter: parentKey.flatMap { centers[$0] }))

            let leftCount = (hub.devices.count + 1) / 2
            for (side, list) in [(true, Array(hub.devices.prefix(leftCount))), (false, Array(hub.devices.dropFirst(leftCount)))] {
                let n = CGFloat(list.count)
                var y0 = center.y - (n - 1) / 2 * rowH
                y0 = max(top + pillH / 2, min(y0, top + bandH - pillH / 2 - (n - 1) * rowH))
                for (j, d) in list.enumerated() {
                    let y = y0 + CGFloat(j) * rowH
                    let x = side ? leftX : rightX
                    slots.append(Slot(
                        device: d, point: CGPoint(x: x, y: y),
                        anchor: CGPoint(x: side ? x + pillW / 2 : x - pillW / 2, y: y),
                        hubPoint: CGPoint(x: cx + (side ? -42 : 42), y: center.y),
                        left: side,
                        color: d.connection?.color ?? hub.color))
                }
            }
            top += bandH
        }
        return (places, slots, contentH)
    }

    private func placeName(for d: NetworkDevice) -> String? {
        topology.node(topology.parent(of: d))?.name
    }

    @ViewBuilder
    private func moveMenu(for d: NetworkDevice) -> some View {
        Button(tr("Részletek…")) { onSelect(d) }
        Menu(tr("Ikon")) {
            Button(tr("Automatikus (\(DeviceKind.guess(d).label))")) { scanner.setKind(d, nil) }
            Divider()
            ForEach(DeviceKind.groups, id: \.title) { group in
                Menu(group.title) {
                    ForEach(group.kinds) { k in
                        Button { scanner.setKind(d, k) } label: { Label(k.label, systemImage: k.symbol) }
                    }
                }
            }
        }
        Menu(tr("Áthelyezés ide")) {
            Button(tr("Router (közvetlenül)")) { topology.assign(d.id, to: nil) }
            ForEach(topology.ordered, id: \.node.id) { item in
                Button(String(repeating: "  ", count: item.depth - 1) + item.node.name) {
                    topology.assign(d.id, to: item.node.id)
                }
            }
        }
    }

    // MARK: Rajzolás

    private func drawLink(_ ctx: GraphicsContext, slot: Slot, phase: CGFloat) {
        let start = slot.hubPoint, end = slot.anchor
        let dx = end.x - start.x
        var path = Path()
        path.move(to: end)
        path.addLine(to: CGPoint(x: end.x + (slot.left ? 30 : -30), y: end.y))
        path.addCurve(to: start,
                      control1: CGPoint(x: start.x + dx * 0.55, y: end.y),
                      control2: CGPoint(x: start.x + dx * 0.25, y: start.y))
        // Vastagság és animációs sebesség a forgalommal arányos (log skála)
        let load = min(1, log10(1 + slot.traffic / 2_000) / 3.5)          // 0 … 1 (≈ 6 MB/s-nál telítődik)
        let width = 1.4 + 3.2 * load
        let speed = 1 + 4 * load
        var glow = ctx
        glow.addFilter(.blur(radius: 4 + 4 * load))
        glow.stroke(path, with: .color(slot.color.opacity(0.3 + 0.35 * load)), lineWidth: width + 3)
        ctx.stroke(path, with: .color(slot.color.opacity(0.75)), lineWidth: width)
        ctx.stroke(path, with: .color(.white.opacity(0.6 + 0.4 * load)),
                   style: StrokeStyle(lineWidth: width + 0.5, lineCap: .round,
                                      dash: [2, load > 0.05 ? 14 : 26],
                                      dashPhase: (slot.left ? phase : -phase) * speed))
        let dot = CGRect(x: end.x - 3 + (slot.left ? 6 : -6), y: end.y - 3, width: 6, height: 6)
        ctx.fill(Path(ellipseIn: dot), with: .color(.white))
    }

    private func drawTrunk(_ ctx: GraphicsContext, from a: CGPoint, to b: CGPoint, color: Color, phase: CGFloat, bend: CGFloat) {
        var p = Path()
        p.move(to: a)
        if bend == 0 {
            p.addLine(to: b)
        } else {
            p.addCurve(to: b, control1: CGPoint(x: a.x + bend, y: a.y + 40), control2: CGPoint(x: b.x + bend, y: b.y - 40))
        }
        var glow = ctx
        glow.addFilter(.blur(radius: 5))
        glow.stroke(p, with: .color(color.opacity(0.5)), lineWidth: 5)
        ctx.stroke(p, with: .color(color), lineWidth: 2)
        ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [2, 18], dashPhase: phase))
    }

    // MARK: Csomópontok

    private var internetNode: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Theme.blue, Theme.blue.opacity(0.3)], center: .center, startRadius: 2, endRadius: 30))
            Image(systemName: "globe.europe.africa.fill")
                .font(.system(size: 28))
                .foregroundStyle(.white, Theme.green)
        }
        .frame(width: 58, height: 58)
        .shadow(color: Theme.blue.opacity(0.8), radius: 18)
    }

    @ViewBuilder
    private func hubView(_ hub: Hub) -> some View {
        let targeted = dropTarget == hub.id
        let linked = hub.node?.linkedMAC.flatMap { mac in scanner.devices.first { $0.id == mac } }
        let title = hub.node?.name ?? scanner.gateway?.displayName ?? tr("Router")
        let subtitle: String = {
            if let n = hub.node {
                var parts = [n.kind.label]
                if let l = linked { parts.append(l.isOnline ? l.ip : tr("offline")) }
                return parts.joined(separator: " · ")
            }
            return [scanner.gateway?.vendorShort, scanner.info?.gateway].compactMap { $0 }.joined(separator: " · ")
        }()
        let size: CGFloat = hub.node == nil ? 92 : 78

        VStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.black.opacity(0.7))
                Circle().stroke(hub.color, lineWidth: targeted ? 5 : 3)
                Circle().stroke(hub.color.opacity(0.3), lineWidth: 10).blur(radius: 6)
                Image(systemName: hub.node?.kind.symbol ?? "wifi")
                    .font(.system(size: hub.node == nil ? 34 : 28, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .scaleEffect(targeted ? 1.12 : 1)
            .shadow(color: hub.color.opacity(0.6), radius: 22)

            VStack(spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                if targeted {
                    Text(tr("Engedd el az áthelyezéshez")).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(hub.color)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(targeted ? hub.color : Theme.stroke))
        }
        .offset(y: hub.node == nil ? 34 : 30)
        .animation(.spring(duration: 0.25), value: targeted)
        .contentShape(Rectangle())
        .onTapGesture {
            if let n = hub.node { onEditNode(n) } else if let g = scanner.gateway { onSelect(g) }
        }
        .contextMenu {
            if let n = hub.node {
                Button(tr("Szerkesztés…")) { onEditNode(n) }
                Button(tr("Törlés"), role: .destructive) { topology.delete(n) }
            }
        }
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first else { return false }
            topology.assign(id, to: hub.node?.id)
            return true
        } isTargeted: { on in
            if on { dropTarget = hub.id } else if dropTarget == hub.id { dropTarget = nil }
        }
    }
}

// MARK: - Eszköz kártya

struct DevicePill: View {
    let device: NetworkDevice
    var place: String? = nil
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(Theme.accent(device), lineWidth: 1.6)
                Image(systemName: device.kind.symbol)
                    .font(.system(size: 13, weight: .semibold))
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(device.trafficTotal >= 5_000 ? Theme.cyan : Theme.dim)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                if let c = device.connection { ConnectionChip(type: c) }
                LatencyBars(ms: device.latencyMs)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(hover ? 0.75 : 0.55), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(hover ? Theme.accent(device).opacity(0.7) : Theme.stroke))
        .overlay(alignment: .topTrailing) {
            if device.isNew {
                Text(tr("ÚJ"))
                    .font(.system(size: 9, weight: .heavy))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Theme.cyan, in: Capsule())
                    .foregroundStyle(.black)
                    .offset(x: -44, y: -6)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(tr("\(device.ip) · \(device.mac.uppercased()) · \(device.vendorText)\nHúzd egy switchre/AP-ra az áthelyezéshez"))
    }

    private var subtitle: String {
        if device.trafficTotal >= 5_000 {
            return "↓ \(Fmt.rate(device.routerDown))  ↑ \(Fmt.rate(device.routerUp))"
        }
        if device.isSelf { return tr("\(device.ip) · ez a Mac") }
        let extra = device.vendorShort ?? (device.isRandomMAC ? tr("privát MAC") : device.mac.uppercased())
        return extra.isEmpty ? device.ip : "\(device.ip) · \(extra)"
    }
}

struct ConnectionChip: View {
    let type: ConnectionType
    var body: some View {
        Text(type.short)
            .font(.system(size: 8.5, weight: .heavy))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .foregroundStyle(type.color)
            .background(type.color.opacity(0.15), in: Capsule())
            .overlay(Capsule().stroke(type.color.opacity(0.6), lineWidth: 0.8))
            .help(type.label)
    }
}

/// Térerő-szerű jelzés a ping válaszidő alapján.
struct LatencyBars: View {
    let ms: Double?

    private var level: Int {
        guard let ms else { return 0 }
        switch ms {
        case ..<10: return 4
        case ..<40: return 3
        case ..<120: return 2
        default: return 1
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level ? Theme.latency(ms) : Color.white.opacity(0.18))
                    .frame(width: 3, height: CGFloat(4 + i * 3))
            }
        }
        .help(ms == nil ? tr("Nem válaszolt pingre") : tr("Ping: \(Fmt.ms(ms))"))
    }
}
