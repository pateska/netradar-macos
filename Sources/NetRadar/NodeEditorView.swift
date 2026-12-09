import SwiftUI

/// Switch / access point / repeater felvétele vagy szerkesztése.
struct NodeEditorView: View {
    @EnvironmentObject var topology: TopologyStore
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss

    @State var node: InfraNode
    let isNew: Bool

    private var parentOptions: [(node: InfraNode, depth: Int)] {
        let banned = isNew ? [] : topology.descendants(of: node.id)
        return topology.ordered.filter { !banned.contains($0.node.id) }
    }

    private var linkCandidates: [NetworkDevice] {
        scanner.devices.filter { d in
            !d.isSelf && !d.isGateway && !d.mac.isEmpty &&
            !topology.nodes.contains { $0.id != node.id && $0.linkedMAC == d.id }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(node.kind.color, lineWidth: 2)
                    Image(systemName: node.kind.symbol).font(.system(size: 20, weight: .bold))
                }
                .frame(width: 46, height: 46)
                Text(isNew ? tr("Új hálózati eszköz") : tr("Hálózati eszköz szerkesztése")).font(.title2.bold())
            }

            Form {
                TextField(tr("Név"), text: $node.name, prompt: Text(tr("pl. Nappali switch")))
                Picker(tr("Típus"), selection: $node.kind) {
                    ForEach(InfraKind.allCases) { k in Label(k.label, systemImage: k.symbol).tag(k) }
                }
                Picker(tr("Csatlakozik ehhez"), selection: $node.parentID) {
                    Text(tr("Router")).tag(UUID?.none)
                    ForEach(parentOptions, id: \.node.id) { item in
                        Text(String(repeating: "   ", count: item.depth - 1) + item.node.name).tag(Optional(item.node.id))
                    }
                }
                Picker(tr("Felderített eszköz"), selection: $node.linkedMAC) {
                    Text(tr("Nincs (pl. buta switch)")).tag(String?.none)
                    ForEach(linkCandidates) { d in
                        Text("\(d.displayName) · \(d.ip)").tag(Optional(d.id))
                    }
                }
                .help(tr("Ha a switchnek / AP-nak van saját IP-je, válaszd ki: így a csomóponton látszik az állapota, és nem jelenik meg külön eszközként."))
                TextField(tr("Megjegyzés"), text: $node.note, prompt: Text(tr("pl. garázs, 8 portos")))
            }
            .formStyle(.grouped)

            Text(tr("Tipp: a térképen az eszközöket egérrel ráhúzhatod a csomópontra, vagy jobb klikk › Áthelyezés ide."))
                .font(.callout)
                .foregroundStyle(Theme.dim)

            HStack {
                if !isNew {
                    Button(tr("Törlés"), role: .destructive) {
                        topology.delete(node)
                        dismiss()
                    }
                }
                Spacer()
                Button(tr("Mégse")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? tr("Hozzáadás") : tr("Mentés")) {
                    topology.save(node)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(node.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

/// Router bejelentkezés (a WiFi sávokhoz).
struct RouterCard: View {
    @EnvironmentObject var scanner: ScanEngine
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showAdmin = false

    var body: some View {
        Card(title: "ROUTER") {
            if let m = scanner.routerModel {
                Text(m).font(.system(size: 12.5, weight: .semibold))
            }
            Text(scanner.routerState.text)
                .font(.system(size: 11.5))
                .foregroundStyle(stateColor)

            switch scanner.routerState {
            case .connected:
                bandSummary
                if let st = scanner.routerStatus {
                    VStack(spacing: 4) {
                        statRow("CPU", st.cpuPercent.map { String(format: "%.0f%%", $0) + (st.cpuCores.map { tr(" · \($0) mag") } ?? "") })
                        statRow(tr("Memória"), st.memPercent.map { String(format: "%.0f%%", $0) + (st.memTotal.map { " / \($0)" } ?? "") })
                        statRow(tr("Üzemidő"), Fmt.duration(st.uptime))
                        statRow(tr("Firmware"), st.firmware)
                    }
                }
                HStack {
                    Button { showAdmin = true } label: { Label(tr("Beállítások…"), systemImage: "slider.horizontal.3") }
                        .controlSize(.small)
                        .help(tr("Fix IP, porttovábbítás, UPnP, DMZ"))
                    Spacer()
                    Button(tr("Kijelentkezés")) { scanner.disconnectRouter() }.controlSize(.small)
                }
                .sheet(isPresented: $showAdmin) { RouterAdminView().environmentObject(scanner) }
            case .needsLogin, .error:
                SecureField(tr("Router admin jelszó"), text: $password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(login)
                Button(busy ? tr("Bejelentkezés…") : tr("Bejelentkezés"), action: login)
                    .controlSize(.small)
                    .disabled(busy || password.isEmpty)
                if let error { Text(error).font(.system(size: 11)).foregroundStyle(Theme.orange) }
                Text(tr("A jelszó a macOS Kulcskarikában tárolódik, a router felé csak titkosított hash megy."))
                    .font(.system(size: 10.5)).foregroundStyle(Theme.dim)
            default:
                EmptyView()
            }
        }
    }

    private func statRow(_ k: String, _ v: String?) -> some View {
        HStack {
            Text(k).foregroundStyle(Theme.dim)
            Spacer()
            Text(v ?? "–").monospacedDigit()
        }
        .font(.system(size: 11.5))
    }

    private var stateColor: Color {
        switch scanner.routerState {
        case .connected: return Theme.green
        case .error: return Theme.orange
        default: return Theme.dim
        }
    }

    private var bandSummary: some View {
        let online = scanner.online
        return HStack(spacing: 10) {
            ForEach([ConnectionType.ghz24, .ghz5, .ghz6, .wired, .guest], id: \.self) { t in
                let n = online.filter { $0.connection == t }.count
                if n > 0 {
                    HStack(spacing: 4) {
                        ConnectionChip(type: t)
                        Text("\(n)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    }
                }
            }
        }
    }

    private func login() {
        guard !password.isEmpty else { return }
        busy = true
        error = nil
        Task {
            error = await scanner.connectRouter(password: password)
            if error == nil { password = "" }
            busy = false
        }
    }
}
