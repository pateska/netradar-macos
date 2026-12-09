import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case map = "Térkép", tree = "Topológia", list = "Lista"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .map: return "point.3.connected.trianglepath.dotted"
        case .tree: return "point.topleft.down.to.point.bottomright.curvepath"
        case .list: return "list.bullet.rectangle"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var traffic: TrafficMonitor
    @EnvironmentObject var topology: TopologyStore
    @State private var mode: ViewMode = .map
    @State private var selected: NetworkDevice?
    @State private var editingNode: NodeEdit?

    var body: some View {
        ZStack {
            Background()
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 32)
                    .padding(.top, 34)
                    .padding(.bottom, 12)
                if scanner.arpHidden {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Theme.orange)
                        Text(tr("A MAC-címekhez engedélyezd a NetRadar-t: Rendszerbeállítások › Adatvédelem és biztonság › Helyi hálózat, majd szkennelj újra."))
                            .font(.system(size: 13))
                        Spacer()
                        Button(tr("Beállítások megnyitása")) { LocalNetworkPermission.openSettings() }
                    }
                    .padding(12)
                    .background(Theme.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.orange.opacity(0.4)))
                    .padding(.horizontal, 32)
                    .padding(.bottom, 8)
                }
                HStack(alignment: .top, spacing: 20) {
                    Group {
                        switch mode {
                        case .map:
                            NetworkMapView(onSelect: { selected = $0 },
                                           onEditNode: { editingNode = NodeEdit(node: $0, isNew: false) },
                                           onShowAll: { mode = .list })
                        case .tree:
                            TopologyView(onSelect: { selected = $0 },
                                         onEditNode: { editingNode = NodeEdit(node: $0, isNew: false) })
                        case .list:
                            DeviceListView(onSelect: { selected = $0 })
                                .padding(.bottom, 20)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    SidePanel()
                        .frame(width: 290)
                        .padding(.bottom, 20)
                }
                .padding(.horizontal, 24)
            }
        }
        .sheet(item: $selected) { d in
            DeviceDetailView(device: d)
                .environmentObject(scanner)
                .environmentObject(topology)
        }
        .sheet(item: $editingNode) { e in
            NodeEditorView(node: e.node, isNew: e.isNew)
                .environmentObject(scanner)
                .environmentObject(topology)
        }
        .onChange(of: scanner.info) { _, info in
            if let name = info?.name { traffic.interface = name }
        }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(tr("WIFI HÁLÓZAT"))
                    Text("·")
                    Text(scanner.info == nil ? tr("OFFLINE") : tr("ONLINE"))
                }
                .font(.system(size: 13, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(Theme.cyan)

                Text(tr("\(scanner.online.count) eszköz csatlakozik"))
                    .font(.system(size: 40, weight: .bold))

                HStack(spacing: 14) {
                    let wan = scanner.routerStatus
                    let down = wan?.wanDown.map { $0 * 8 / 1_000_000 } ?? traffic.down
                    let up = wan?.wanUp.map { $0 * 8 / 1_000_000 } ?? traffic.up
                    Label(tr("\(wan?.wanDown != nil ? tr("Internet") : tr("Letöltés")) most \(Fmt.mbit(down)) Mbit/s"), systemImage: "arrow.down")
                    Text("·").foregroundStyle(Theme.dim)
                    Label(tr("Feltöltés \(Fmt.mbit(up)) Mbit/s"), systemImage: "arrow.up")
                    if let m = scanner.mobile, let lt = m.linkType {
                        Text("·").foregroundStyle(Theme.dim)
                        Label(tr("\(lt) · \(m.primary.quality.lowercased()) jel"), systemImage: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(m.primary.color)
                    }
                }
                .font(.system(size: 15))
                .foregroundStyle(Theme.dim)
                .monospacedDigit()
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 10) {
                Group {
                    if scanner.isScanning {
                        HStack(spacing: 8) {
                            ProgressView(value: scanner.progress).frame(width: 120)
                            Text(scanner.status)
                        }
                    } else if let t = scanner.lastScan {
                        Text(tr("Frissítve \(Fmt.relative(t)) · \(scanner.info?.name ?? "")"))
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)

                HStack(spacing: 10) {
                    Picker("", selection: $mode) {
                        ForEach(ViewMode.allCases) { m in
                            Label(trKey(m.rawValue), systemImage: m.symbol).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)

                    Button {
                        editingNode = NodeEdit(node: InfraNode(name: "", kind: .networkSwitch), isNew: true)
                    } label: {
                        Label(tr("Switch / AP"), systemImage: "plus")
                    }
                    .help(tr("Saját switch, access point vagy repeater felvétele a térképre"))

                    Button {
                        Task { await scanner.scan() }
                    } label: {
                        Label(tr("Szkennelés"), systemImage: "arrow.clockwise")
                    }
                    .disabled(scanner.isScanning)
                    .keyboardShortcut("r")
                }
            }
        }
    }
}

struct Background: View {
    var body: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.green.opacity(0.10), .clear], center: .init(x: 0.42, y: 0.5), startRadius: 10, endRadius: 600)
            RadialGradient(colors: [Theme.blue.opacity(0.08), .clear], center: .init(x: 0.42, y: 0.05), startRadius: 10, endRadius: 400)
        }
        .ignoresSafeArea()
    }
}

struct Card<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(Theme.cyan)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.stroke))
    }
}

struct NodeEdit: Identifiable {
    let node: InfraNode
    let isNew: Bool
    var id: UUID { node.id }
}
