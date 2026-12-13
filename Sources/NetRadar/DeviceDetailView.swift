import SwiftUI
import AppKit

struct DeviceDetailView: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var topology: TopologyStore
    @Environment(\.dismiss) private var dismiss
    let device: NetworkDevice
    @State private var name = ""
    @State private var pinging = false
    @State private var adminTab: AdminTab?

    private var live: NetworkDevice { scanner.devices.first { $0.id == device.id } ?? device }

    var body: some View {
        let d = live
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Theme.accent(d), lineWidth: 2)
                    Image(systemName: d.kind.symbol).font(.system(size: 24))
                }
                .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(d.displayName).font(.title2.bold())
                    KindMenu(device: d)
                    HStack(spacing: 6) {
                        Circle().fill(d.isOnline ? Theme.green : .gray).frame(width: 7, height: 7)
                        Text(d.isOnline ? tr("Online") : tr("Offline · utoljára \(Fmt.relative(d.lastSeen))"))
                        Text("·")
                        Text(d.kind.label)
                    }
                    .font(.callout)
                    .foregroundStyle(Theme.dim)
                }
            }

            HStack {
                TextField(tr("Saját név (pl. Apa PC)"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button(tr("Mentés"), action: save)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                row(tr("IP-cím"), d.ip, copy: true)
                row(tr("MAC-cím"), d.mac.isEmpty ? tr("– (Helyi hálózat engedély szükséges)") : d.mac.uppercased(), copy: !d.mac.isEmpty)
                row(tr("MAC típusa"), d.isRandomMAC ? tr("Privát / véletlenszerű (lokálisan kiosztott)") : tr("Gyári (globálisan egyedi)"))
                row(tr("Gyártó"), d.vendorText)
                row(tr("DNS név"), d.hostname ?? "–")
                row(tr("Bonjour (mDNS)"), d.mdnsName ?? "–")
                row(tr("NetBIOS"), d.netbiosName ?? "–")
                row(tr("Interfész"), d.interface)
                if d.isSelf, let bps = NetworkProbe.linkSpeed(d.interface) {
                    let wired = ConnectionType.currentMac(interface: d.interface) == .wired
                    GridRow {
                        Text(tr("Kapcsolati sebesség")).foregroundStyle(Theme.dim)
                        HStack(spacing: 6) {
                            Text(Fmt.linkSpeed(bps)).monospacedDigit()
                            if wired && bps <= 100_000_000 {
                                Label(tr("lassú link – a kábel vagy az adapter fékez"), systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Theme.orange).font(.system(size: 11))
                            }
                        }
                    }
                }
                row(tr("Kapcsolat"), d.connection?.label ?? tr("Ismeretlen (router bejelentkezés szükséges)"))
                if d.routerName != nil { row(tr("Név a routerben"), d.routerName ?? "") }
                if case .connected = scanner.routerState, !d.isGateway, !d.mac.isEmpty {
                    GridRow {
                        Text(tr("Fix IP")).foregroundStyle(Theme.dim)
                        HStack(spacing: 8) {
                            if let l = scanner.routerConfig?.leases.first(where: { $0.mac == d.mac }) {
                                Text(l.ip).monospaced()
                                Image(systemName: "pin.fill").foregroundStyle(Theme.cyan).font(.system(size: 10))
                            } else {
                                Text(scanner.routerConfig == nil ? "…" : tr("nincs (a router osztja ki)")).foregroundStyle(Theme.dim)
                            }
                            Button(tr("Router beállítások…")) { adminTab = .leases }
                                .controlSize(.small)
                        }
                    }
                }
                GridRow {
                    Text(tr("Csatlakozik ehhez")).foregroundStyle(Theme.dim)
                    Picker("", selection: Binding(
                        get: { topology.parent(of: d) },
                        set: { topology.assign(d.id, to: $0) })) {
                        Text(tr("Router (közvetlenül)")).tag(UUID?.none)
                        ForEach(topology.ordered, id: \.node.id) { item in
                            Text(String(repeating: "   ", count: item.depth - 1) + item.node.name).tag(Optional(item.node.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    .disabled(d.isGateway)
                }
                row(tr("Ping"), Fmt.ms(d.latencyMs))
                if d.routerDown != nil || d.totalDown != nil {
                    row(tr("Sebesség most"), "↓ \(Fmt.rate(d.routerDown))   ↑ \(Fmt.rate(d.routerUp))")
                    row(tr("Összes forgalom"), "↓ \(Fmt.bytes(d.totalDown))   ↑ \(Fmt.bytes(d.totalUp))")
                    row(tr("Csúcs letöltés"), Fmt.rate(d.maxDown))
                    row(tr("Kapcsolódva"), Fmt.duration(d.onlineSeconds.map(Double.init)))
                    if let h = scanner.trafficHistory[d.id], h.count > 1 {
                        GridRow {
                            Text(tr("Utolsó 2 perc")).foregroundStyle(Theme.dim)
                            Sparkline(values: h).frame(height: 30)
                        }
                    }
                }
                row(tr("Első látás"), Fmt.date(d.firstSeen))
                row(tr("Utolsó látás"), d.isOnline ? tr("most") : Fmt.date(d.lastSeen))
                if d.isGateway { row(tr("Szerep"), tr("Alapértelmezett átjáró (router)")) }
            }
            .font(.system(size: 13))

            HStack {
                Button {
                    pinging = true
                    Task { await scanner.repingDevice(d); pinging = false }
                } label: {
                    Label(pinging ? tr("Pingelés…") : tr("Ping"), systemImage: "waveform.path.ecg")
                }
                .disabled(pinging || d.isSelf)

                Button(tr("Megnyitás böngészőben"), systemImage: "safari") {
                    NSWorkspace.shared.open(URL(string: "http://\(d.ip)")!)
                }

                if !d.isOnline {
                    Button(tr("Elfelejtés"), systemImage: "trash", role: .destructive) {
                        scanner.forget(d)
                        dismiss()
                    }
                }
                Spacer()
                Button(tr("Bezárás")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .sheet(item: $adminTab) { t in RouterAdminView(tab: t).environmentObject(scanner) }
        .task {
            if case .connected = scanner.routerState, scanner.routerConfig == nil { try? await scanner.loadRouterConfig() }
        }
        .onAppear { name = device.customName ?? "" }
    }

    private func save() {
        scanner.rename(live, to: name)
        dismiss()
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String, copy: Bool = false) -> some View {
        GridRow {
            Text(label).foregroundStyle(Theme.dim)
            HStack(spacing: 6) {
                Text(value).textSelection(.enabled).monospaced(copy)
                if copy {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help(tr("Másolás"))
                }
            }
        }
    }
}

struct Sparkline: View {
    let values: [Double]
    var body: some View {
        GeometryReader { g in
            let maxV = max(values.max() ?? 1, 1)
            let step = g.size.width / CGFloat(max(values.count - 1, 1))
            let pts = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: g.size.height * (1 - CGFloat(v / maxV)))
            }
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: g.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                }
                .fill(Theme.cyan.opacity(0.2))
                Path { p in p.addLines(pts) }.stroke(Theme.cyan, lineWidth: 1.5)
            }
        }
    }
}

/// Ikon / eszköztípus választó (csoportosítva), "Automatikus" visszaállítással.
struct KindMenu: View {
    @EnvironmentObject var scanner: ScanEngine
    let device: NetworkDevice

    var body: some View {
        Menu {
            Button {
                scanner.setKind(device, nil)
            } label: {
                Label(tr("Automatikus (\(DeviceKind.guess(device).label))"), systemImage: "wand.and.stars")
            }
            Divider()
            ForEach(DeviceKind.groups, id: \.title) { group in
                Menu(group.title) {
                    ForEach(group.kinds) { k in
                        Button { scanner.setKind(device, k) } label: { Label(k.label, systemImage: k.symbol) }
                    }
                }
            }
        } label: {
            Label(tr("Ikon: \(device.kind.label)\(device.customKind == nil ? " (auto)" : "")"), systemImage: device.kind.symbol)
                .font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}
