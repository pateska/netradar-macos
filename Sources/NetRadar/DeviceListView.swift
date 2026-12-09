import SwiftUI
import AppKit

struct DeviceListView: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var topology: TopologyStore
    var onSelect: (NetworkDevice) -> Void

    @State private var search = ""
    @State private var showOffline = false
    @State private var selection: NetworkDevice.ID?
    @State private var sortOrder = [KeyPathComparator(\NetworkDevice.ipSortKey)]

    private var rows: [NetworkDevice] {
        let q = search.lowercased()
        return scanner.devices
            .filter { showOffline || $0.isOnline }
            .filter {
                q.isEmpty || [$0.displayName, $0.ip, $0.mac, $0.vendorText, $0.resolvedName ?? ""]
                    .contains { $0.lowercased().contains(q) }
            }
            .sorted(using: sortOrder)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                    TextField(tr("Keresés név, IP, MAC vagy gyártó szerint"), text: $search)
                        .textFieldStyle(.plain)
                }
                .padding(8)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.stroke))

                Toggle(tr("Offline eszközök is"), isOn: $showOffline)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Button(tr("Exportálás CSV-be…"), systemImage: "square.and.arrow.up", action: exportCSV)
            }

            Table(of: NetworkDevice.self, selection: $selection, sortOrder: $sortOrder) {
                Group {
                    TableColumn("", value: \NetworkDevice.onlineSort) { (d: NetworkDevice) in StatusDot(online: d.isOnline) }
                        .width(14)
                    TableColumn(tr("Név"), value: \NetworkDevice.nameSort) { (d: NetworkDevice) in NameCell(d: d) }
                        .width(min: 180, ideal: 230)
                    TableColumn(tr("IP-cím"), value: \NetworkDevice.ipSortKey) { (d: NetworkDevice) in MonoCell(text: d.ip) }
                        .width(min: 100, ideal: 120)
                    TableColumn(tr("MAC-cím"), value: \NetworkDevice.mac) { (d: NetworkDevice) in MACCell(d: d) }
                        .width(min: 150, ideal: 165)
                    TableColumn(tr("Gyártó"), value: \NetworkDevice.vendorText) { (d: NetworkDevice) in DimCell(text: d.vendorText, dim: d.vendor == nil) }
                        .width(min: 120, ideal: 190)
                }
                Group {
                    TableColumn(tr("Kapcsolat"), value: \NetworkDevice.connectionSort) { (d: NetworkDevice) in ConnCell(type: d.connection) }
                        .width(min: 90, ideal: 110)
                    TableColumn(tr("Forgalom most"), value: \NetworkDevice.trafficTotal) { (d: NetworkDevice) in TrafficCell(d: d) }
                        .width(min: 130, ideal: 170)
                    TableColumn(tr("Összesen ↓"), value: \NetworkDevice.totalDownSort) { (d: NetworkDevice) in DimCell(text: Fmt.bytes(d.totalDown), dim: true) }
                        .width(min: 70, ideal: 85)
                    TableColumn(tr("Csatlakozik"), sortUsing: KeyPathComparator(\NetworkDevice.ipSortKey)) { (d: NetworkDevice) in DimCell(text: placeName(d), dim: true) }
                        .width(min: 80, ideal: 110)
                    TableColumn(tr("Ping"), value: \NetworkDevice.latencySort) { (d: NetworkDevice) in PingCell(ms: d.latencyMs) }
                        .width(60)
                    TableColumn(tr("Utoljára"), value: \NetworkDevice.lastSeenSort) { (d: NetworkDevice) in
                        DimCell(text: d.isOnline ? tr("online") : Fmt.relative(d.lastSeen), dim: true)
                    }
                    .width(min: 70, ideal: 90)
                }
            } rows: {
                ForEach(rows) { TableRow($0) }
            }
            .contextMenu(forSelectionType: NetworkDevice.ID.self) { ids in
                if let id = ids.first, let d = scanner.devices.first(where: { $0.id == id }) {
                    Button(tr("Részletek…")) { onSelect(d) }
                    Button(tr("IP másolása")) { copy(d.ip) }
                    Button(tr("MAC másolása")) { copy(d.mac.uppercased()) }
                    Button(tr("Megnyitás böngészőben")) { NSWorkspace.shared.open(URL(string: "http://\(d.ip)")!) }
                    Menu(tr("Áthelyezés ide")) {
                        Button(tr("Router (közvetlenül)")) { topology.assign(d.id, to: nil) }
                        ForEach(topology.ordered, id: \.node.id) { item in
                            Button(item.node.name) { topology.assign(d.id, to: item.node.id) }
                        }
                    }
                }
            } primaryAction: { ids in
                if let id = ids.first, let d = scanner.devices.first(where: { $0.id == id }) { onSelect(d) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.stroke))
        }
    }

    private func placeName(_ d: NetworkDevice) -> String {
        d.isGateway ? "–" : (topology.node(topology.parent(of: d))?.name ?? tr("Router"))
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "halozat-eszkozok.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func q(_ s: String) -> String { "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        var lines = [tr("Név,IP,MAC,Gyártó,Hosztnév,Ping (ms),Online,Első látás,Utolsó látás")]
        for d in rows {
            lines.append([
                q(d.displayName), d.ip, d.mac.uppercased(), q(d.vendorText), q(d.resolvedName ?? ""),
                d.latencyMs.map { String(format: "%.1f", $0) } ?? "", d.isOnline ? tr("igen") : tr("nem"),
                Fmt.date(d.firstSeen), Fmt.date(d.lastSeen),
            ].joined(separator: ","))
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Cellák

private struct StatusDot: View {
    let online: Bool
    var body: some View {
        Circle().fill(online ? Theme.green : Color.gray.opacity(0.5)).frame(width: 8, height: 8)
    }
}

private struct NameCell: View {
    let d: NetworkDevice
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: d.kind.symbol).frame(width: 18).foregroundStyle(Theme.accent(d))
            Text(d.displayName).fontWeight(.medium)
            if d.isNew {
                Text(tr("ÚJ")).font(.system(size: 9, weight: .heavy))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.cyan, in: Capsule()).foregroundStyle(.black)
            }
        }
        .opacity(d.isOnline ? 1 : 0.5)
    }
}

private struct MonoCell: View {
    let text: String
    var body: some View { Text(text).monospaced().textSelection(.enabled) }
}

private struct DimCell: View {
    let text: String
    let dim: Bool
    var body: some View { Text(text).foregroundStyle(dim ? Theme.dim : Color.primary) }
}

private struct MACCell: View {
    let d: NetworkDevice
    var body: some View {
        HStack(spacing: 4) {
            Text(d.mac.uppercased()).monospaced().textSelection(.enabled)
            if d.isRandomMAC {
                Image(systemName: "eye.slash").font(.caption).foregroundStyle(Theme.orange)
                    .help(tr("Privát (véletlenszerű) MAC-cím – a telefon/laptop álcázza a valódit"))
            }
        }
    }
}

private struct ConnCell: View {
    let type: ConnectionType?
    var body: some View {
        if let c = type {
            HStack(spacing: 5) {
                ConnectionChip(type: c)
                Text(c.label).foregroundStyle(Theme.dim)
            }
        } else {
            Text("–").foregroundStyle(Theme.dim)
        }
    }
}

private struct TrafficCell: View {
    let d: NetworkDevice
    var body: some View {
        if d.routerDown == nil {
            Text("–").foregroundStyle(Theme.dim)
        } else {
            HStack(spacing: 8) {
                Text("↓ " + Fmt.rate(d.routerDown))
                    .foregroundStyle((d.routerDown ?? 0) > 5_000 ? Theme.cyan : Theme.dim)
                Text("↑ " + Fmt.rate(d.routerUp))
                    .foregroundStyle((d.routerUp ?? 0) > 5_000 ? Theme.green : Theme.dim)
            }
            .monospacedDigit()
        }
    }
}

private struct PingCell: View {
    let ms: Double?
    var body: some View {
        Text(Fmt.ms(ms)).monospacedDigit().foregroundStyle(Theme.latency(ms))
    }
}
