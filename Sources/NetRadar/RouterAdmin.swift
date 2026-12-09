import SwiftUI

// MARK: - Router beállítások: fix IP, porttovábbítás, UPnP, DMZ

struct StaticLease: Identifiable, Hashable {
    var id: String { mac }
    var mac: String       // normalizált, kisbetűs
    var ip: String
    var name: String
}

struct PortForward: Identifiable, Hashable {
    var id: String { "\(name)|\(proto)|\(externalPort)|\(ip)|\(internalPort)" }
    var name: String
    var service: String = "manual"
    var proto: String      // TCP, UDP, ALL
    var externalPort: String
    var ip: String
    var internalPort: String

    var protoLabel: String { proto == "ALL" ? "TCP+UDP" : proto }
}

struct UPnPMapping: Identifiable, Hashable {
    var id: String { "\(ip)|\(proto)|\(externalPort)" }
    var name: String
    var proto: String
    var externalPort: String
    var ip: String
    var internalPort: String
}

struct RouterConfig {
    var leases: [StaticLease] = []
    var forwards: [PortForward] = []
    var forwardsEnabled = true
    var upnpOn = false
    var upnp: [UPnPMapping] = []
    var dmzOn = false
    var dmzBlocked = false      // a router szerint porttovábbítás mellett nem kapcsolható
    var dmzIP: String?
    var qosOn = false
    var qosUpMbps: Double = 0      // 0 = nincs megadva
    var qosDownMbps: Double = 0
    var lanPrefix = "192.168.31."
    var loadedAt = Date()
}

extension ScanEngine {
    private static func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// A négy beállításcsoport beolvasása (csak olvasás).
    func loadRouterConfig() async throws {
        let r = try await loggedInRouter()
        var cfg = RouterConfig()
        if let gw = info?.gateway, let dot = gw.lastIndex(of: ".") { cfg.lanPrefix = String(gw[...dot]) }

        if let j = await r.tryGet("xqnetwork/macbind_info") {
            cfg.leases = (j["list"] as? [[String: Any]] ?? []).compactMap { e in
                let mac = MAC.normalize(Self.str(e["mac"])), ip = Self.str(e["ip"])
                guard !mac.isEmpty, !ip.isEmpty else { return nil }
                return StaticLease(mac: mac, ip: ip, name: Self.str(e["name"]))
            }.sorted { IPv4.parse($0.ip) ?? 0 < IPv4.parse($1.ip) ?? 0 }
        }
        if let j = await r.tryGet("xqsystem/get_vs_rules") {
            cfg.forwardsEnabled = Self.str(j["status"]) != "0"
            cfg.forwards = (j["list"] as? [[String: Any]] ?? []).map { e in
                PortForward(name: Self.str(e["name"]), service: Self.str(e["service"]).isEmpty ? "manual" : Self.str(e["service"]),
                            proto: Self.str(e["protocol"]).uppercased(),
                            externalPort: Self.str(e["export"] ?? e["srcport"]), ip: Self.str(e["ip"] ?? e["destip"]),
                            internalPort: Self.str(e["inport"] ?? e["destport"]))
            }
        }
        if let j = await r.tryGet("xqsystem/upnp") {
            cfg.upnpOn = Self.str(j["status"]) == "1"
            cfg.upnp = (j["list"] as? [[String: Any]] ?? []).map { e in
                UPnPMapping(name: Self.str(e["name"]), proto: Self.str(e["protocol"]), externalPort: Self.str(e["rport"]),
                            ip: Self.str(e["ip"]), internalPort: Self.str(e["cport"]))
            }
        }
        if let j = await r.tryGet("misystem/qos_info") {
            let st = j["status"] as? [String: Any] ?? [:]
            cfg.qosOn = Self.str(st["on"]) == "1"
            let band = j["band"] as? [String: Any] ?? [:]
            cfg.qosUpMbps = Double(Self.str(band["upload"])) ?? 0
            cfg.qosDownMbps = Double(Self.str(band["download"])) ?? 0
        }
        if let j = await r.tryGet("xqsystem/dmz") {
            let st = Self.str(j["status"])
            cfg.dmzOn = st == "1"
            cfg.dmzBlocked = st == "2"
            let ip = Self.str(j["ip"])
            cfg.dmzIP = ip.isEmpty ? nil : ip
        }
        cfg.loadedAt = Date()
        routerConfig = cfg
    }

    // Minden alábbi hívás módosít: csak a felhasználó megerősítése után futtatjuk (lásd RouterAdminView).

    func setStaticIP(mac: String, ip: String, name: String, replacing old: StaticLease?) async throws {
        let r = try await loggedInRouter()
        if let old { _ = try await r.post("xqnetwork/mac_unbind", form: [("mac", old.mac.uppercased())]) }
        let item: [[String: String]] = [["ip": ip, "mac": mac.uppercased(), "name": name]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
        do {
            _ = try await r.post("xqnetwork/mac_bind", form: [("data", json)])
        } catch {
            // ha a régit már töröltük, próbáljuk visszaállítani
            if let old {
                let back = String(decoding: (try? JSONSerialization.data(withJSONObject:
                    [["ip": old.ip, "mac": old.mac.uppercased(), "name": old.name]])) ?? Data(), as: UTF8.self)
                _ = try? await r.post("xqnetwork/mac_bind", form: [("data", back)])
            }
            throw error
        }
        try await loadRouterConfig()
    }

    func removeStaticIP(_ lease: StaticLease) async throws {
        let r = try await loggedInRouter()
        _ = try await r.post("xqnetwork/mac_unbind", form: [("mac", lease.mac.uppercased())])
        try await loadRouterConfig()
    }

    func addPortForward(_ f: PortForward) async throws {
        let r = try await loggedInRouter()
        _ = try await r.post("xqsystem/set_vs_rules", form: [
            ("name", f.name), ("service", f.service), ("protocol", f.proto),
            ("export", f.externalPort), ("ip", f.ip), ("inport", f.internalPort)])
        try await loadRouterConfig()
    }

    func removePortForward(_ f: PortForward) async throws {
        let r = try await loggedInRouter()
        _ = try await r.post("xqsystem/del_vs_rules", form: [
            ("name", f.name), ("service", f.service), ("protocol", f.proto),
            ("export", f.externalPort), ("inport", f.internalPort), ("ip", f.ip)])
        try await loadRouterConfig()
    }

    func setUPnP(_ on: Bool) async throws {
        let r = try await loggedInRouter()
        _ = try await r.action("xqsystem/upnp_switch", query: [("switch", on ? "1" : "0")])
        try await loadRouterConfig()
    }

    /// nil = DMZ kikapcsolása.
    func setDMZ(_ ip: String?) async throws {
        let r = try await loggedInRouter()
        if let ip {
            _ = try await r.post("xqsystem/set_dmz", form: [("ip", ip)])
        } else {
            _ = try await r.action("xqsystem/dmz_off")
        }
        try? await Task.sleep(for: .seconds(3))   // a router újratölti a tűzfalat
        try await loadRouterConfig()
    }

    func setQoS(on: Bool, upMbps: Double?, downMbps: Double?) async throws {
        let r = try await loggedInRouter()
        if let upMbps, let downMbps {
            _ = try await r.post("misystem/set_band", form: [("manual", "1"),
                ("upload", String(format: "%.2f", upMbps)), ("download", String(format: "%.2f", downMbps))])
        }
        _ = try await r.action("misystem/qos_switch", query: [("on", on ? "1" : "0")])
        try await loadRouterConfig()
    }

    /// Frissítés keresése: a router a Xiaomi szerverétől kérdezi le (csak gombnyomásra hívjuk).
    func checkFirmware() async throws -> FirmwareCheck {
        let r = try await loggedInRouter()
        let j = try await r.action("xqsystem/check_rom_update")
        let ver = Self.str(j["ispver"]).isEmpty ? Self.str(j["version"]) : Self.str(j["ispver"])
        return FirmwareCheck(needUpdate: Self.str(j["needUpdate"]) == "1", version: ver,
                             buildTime: Self.str(j["buildTime"]), size: Double(Self.str(j["fileSize"])),
                             changelog: Self.str(j["changeLog"] ?? j["changelog"] ?? j["description"]))
    }

    /// A router naplócsomagja: a router elkészíti, mi letöltjük a Letöltések mappába.
    func downloadRouterLog() async throws -> URL {
        let r = try await loggedInRouter()
        let j = try await r.action("misystem/sys_log")
        let path = Self.str(j["path"])
        guard !path.isEmpty, let host = info?.gateway, path.hasPrefix(host + "/"),
              let url = URL(string: "http://" + path) else {
            throw XiaomiRouter.RouterError.rejected(tr("A router nem adott letölthető naplót."))
        }
        let (tmp, resp) = try await URLSession.shared.download(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw XiaomiRouter.RouterError.rejected(tr("A napló letöltése nem sikerült.")) }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let dest = downloads.appendingPathComponent("router-naplo-" + url.lastPathComponent.replacingOccurrences(of: ":", with: "-"))
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    func rebootRouter() async throws {
        let r = try await loggedInRouter()
        _ = try await r.action("xqsystem/reboot", query: [("client", "web")])
        routerRebooting = true
        routerState = .error(tr("A router újraindul… (1–3 perc). Utána magától visszacsatlakozik."))
        routerConfig = nil
        guard let gw = info?.gateway else { return }
        Task { [weak self] in
            // megvárjuk, amíg tényleg leáll, majd amíg újra válaszol
            try? await Task.sleep(for: .seconds(45))
            for _ in 0..<40 {
                if await XiaomiRouter.probe(host: gw) != nil {
                    // a webes felület hamarabb válaszol, mint ahogy a bejelentkezés működik: várunk még egy kicsit,
                    // hogy egy félig elindult router ne tűnjön hibás jelszónak
                    try? await Task.sleep(for: .seconds(25))
                    await MainActor.run { self?.routerRebooting = false }
                    await self?.refreshRouterData(persist: false)
                    return
                }
                try? await Task.sleep(for: .seconds(8))
            }
            await MainActor.run {
                self?.routerRebooting = false
                self?.routerState = .error(tr("A router nem jött vissza 6 percen belül. Ellenőrizd, hogy be van-e kapcsolva."))
            }
        }
    }

    func deviceName(ip: String) -> String? {
        devices.first { $0.ip == ip }?.displayName
    }
    func deviceName(mac: String) -> String? {
        devices.first { $0.mac == mac }?.displayName
    }
}

// MARK: - Megerősítendő módosítás

struct PendingChange: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var button: String
    var destructive = false
    var done = tr("Elmentve a routerben.")
    var run: () async throws -> Void
}

/// Egységes megerősítés + futtatás + eredmény kijelzés.
struct ChangeRunner: ViewModifier {
    @Binding var pending: PendingChange?
    @Binding var status: AdminStatus?

    func body(content: Content) -> some View {
        content.confirmationDialog(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { p in
            Button(p.button, role: p.destructive ? .destructive : nil) {
                status = .working
                Task {
                    do { try await p.run(); status = .ok(p.done) }
                    catch { status = .error(error.localizedDescription) }
                }
            }
            Button(tr("Mégse"), role: .cancel) {}
        } message: { p in
            Text(p.message)
        }
    }
}

enum AdminStatus: Equatable {
    case working, ok(String), error(String)
}

// MARK: - Ablak

enum AdminTab: String, CaseIterable, Identifiable {
    case leases = "Fix IP", forwards = "Porttovábbítás", upnp = "UPnP", dmz = "DMZ", qos = "QoS", system = "Rendszer"
    var id: String { rawValue }
}

struct RouterAdminView: View {
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss
    @State var tab: AdminTab = .leases
    @State private var pending: PendingChange?
    @State private var status: AdminStatus?
    @State private var loading = false
    @State private var editingLease: LeaseDraft?
    @State private var addingForward = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.cyan)
                Text(tr("Router beállítások")).font(.system(size: 17, weight: .bold))
                Spacer()
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(loading).help(tr("Újraolvasás a routerből"))
                Button(tr("Kész")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("", selection: $tab) {
                ForEach(AdminTab.allCases) { Text(trKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()

            statusBar

            Group {
                if let cfg = scanner.routerConfig {
                    switch tab {
                    case .leases: leasesTab(cfg)
                    case .forwards: forwardsTab(cfg)
                    case .upnp: upnpTab(cfg)
                    case .dmz: dmzTab(cfg)
                    case .qos: QoSPanel(cfg: cfg) { change in pending = change }.environmentObject(scanner)
                    case .system: SystemPanel { change in pending = change }.environmentObject(scanner)
                    }
                } else {
                    VStack { Spacer(); ProgressView(tr("Beolvasás a routerből…")); Spacer() }.frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(22)
        .frame(width: 760, height: 580)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .modifier(ChangeRunner(pending: $pending, status: $status))
        .sheet(item: $editingLease) { d in
            StaticIPForm(draft: d) { change in propose(change) }
                .environmentObject(scanner)
        }
        .sheet(isPresented: $addingForward) {
            PortForwardForm { change in propose(change) }
                .environmentObject(scanner)
        }
        .task { await reload() }
    }

    /// Az űrlap-lap bezáródása után kérjük a megerősítést (két egymásra nyíló ablak nem jelenik meg).
    private func propose(_ change: PendingChange) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { pending = change }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do { try await scanner.loadRouterConfig() } catch { status = .error(error.localizedDescription) }
    }

    @ViewBuilder private var statusBar: some View {
        switch status {
        case .working:
            HStack { ProgressView().controlSize(.small); Text(tr("Mentés a routerbe…")).font(.system(size: 12)) }
        case .ok(let m):
            Label(m, systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.green)
        case .error(let m):
            Label(m, systemImage: "xmark.octagon.fill").font(.system(size: 12)).foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }

    // MARK: Fix IP

    private func leasesTab(_ cfg: RouterConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("Ezek az eszközök mindig ugyanazt az IP-címet kapják a routertől."))
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                Spacer()
                Button { editingLease = LeaseDraft(old: nil, mac: "", ip: "", name: "") } label: {
                    Label(tr("Hozzáadás"), systemImage: "plus")
                }
            }
            Table(cfg.leases) {
                TableColumn(tr("Eszköz")) { l in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(scanner.deviceName(mac: l.mac) ?? (l.name.isEmpty ? "–" : l.name)).fontWeight(.medium)
                        if let n = scanner.deviceName(mac: l.mac), n != l.name, !l.name.isEmpty {
                            Text(tr("a routerben: \(l.name)")).font(.system(size: 10)).foregroundStyle(Theme.dim)
                        }
                    }
                }
                TableColumn(tr("Fix IP")) { l in Text(l.ip).monospaced() }.width(120)
                TableColumn("MAC") { l in Text(l.mac.uppercased()).monospaced().foregroundStyle(Theme.dim) }.width(150)
                TableColumn(tr("Állapot")) { l in leaseState(l) }.width(110)
                TableColumn("") { l in
                    HStack(spacing: 10) {
                        Button { editingLease = LeaseDraft(old: l, mac: l.mac, ip: l.ip, name: l.name) } label: {
                            Image(systemName: "pencil")
                        }.help(tr("IP módosítása"))
                        Button { pending = removeLease(l) } label: { Image(systemName: "trash") }
                            .help(tr("Fix IP törlése"))
                    }
                    .buttonStyle(.borderless)
                }.width(60)
            }
        }
    }

    @ViewBuilder private func leaseState(_ l: StaticLease) -> some View {
        if let d = scanner.devices.first(where: { $0.mac == l.mac }), d.isOnline {
            if d.ip == l.ip { Label(tr("online"), systemImage: "circle.fill").foregroundStyle(Theme.green).font(.system(size: 11)) }
            else { Text(tr("most: \(d.ip)")).foregroundStyle(Theme.orange).font(.system(size: 11)).help(tr("Az eszköz a következő újracsatlakozáskor kapja meg a fix IP-t.")) }
        } else {
            Text(tr("offline")).foregroundStyle(Theme.dim).font(.system(size: 11))
        }
    }

    private func removeLease(_ l: StaticLease) -> PendingChange {
        let n = scanner.deviceName(mac: l.mac) ?? l.name
        return PendingChange(title: tr("Törlöd a fix IP-t?"),
            message: tr("\(n) (\(l.ip)) ezután bármilyen szabad címet kaphat. Ha porttovábbítás vagy DMZ mutat erre a címre, az később másik eszközre kerülhet."),
            button: tr("Fix IP törlése"), destructive: true) { [scanner] in try await scanner.removeStaticIP(l) }
    }

    // MARK: Porttovábbítás

    private func forwardsTab(_ cfg: RouterConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("Kívülről érkező kapcsolatok átirányítása egy belső eszköz portjára (max. 20 szabály)."))
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                Spacer()
                Button { addingForward = true } label: { Label(tr("Új szabály"), systemImage: "plus") }
                    .disabled(cfg.forwards.count >= 20)
            }
            if cfg.dmzOn {
                Label(tr("A DMZ be van kapcsolva (\(dmzTarget(cfg))). A router felülete szerint a kettő nem mindig használható együtt; ha a router elutasítja, itt kiírjuk."),
                      systemImage: "info.circle")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.orange)
            }
            if cfg.forwards.isEmpty {
                emptyState(tr("Nincs porttovábbítási szabály."), symbol: "arrow.right.arrow.left")
            } else {
                Table(cfg.forwards) {
                    TableColumn(tr("Név")) { f in Text(f.name).fontWeight(.medium) }
                    TableColumn(tr("Protokoll")) { f in Text(f.protoLabel) }.width(80)
                    TableColumn(tr("Külső port")) { f in Text(f.externalPort).monospaced() }.width(90)
                    TableColumn(tr("Cél")) { f in
                        Text("\(scanner.deviceName(ip: f.ip) ?? f.ip) : \(f.internalPort)").lineLimit(1)
                    }
                    TableColumn("") { f in
                        Button { pending = removeForward(f) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }.width(30)
                }
            }
        }
    }

    private func removeForward(_ f: PortForward) -> PendingChange {
        PendingChange(title: tr("Törlöd a szabályt?"),
            message: tr("\(f.name): külső \(f.protoLabel) \(f.externalPort) → \(scanner.deviceName(ip: f.ip) ?? f.ip):\(f.internalPort). Ezután kívülről nem lesz elérhető ezen a porton."),
            button: tr("Szabály törlése"), destructive: true) { [scanner] in try await scanner.removePortForward(f) }
    }

    // MARK: UPnP

    private func upnpTab(_ cfg: RouterConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("UPnP / NAT-PMP")).font(.system(size: 14, weight: .semibold))
                    Text(tr("A programok (játékok, konzolok, torrent, Tailscale) maguk nyithatnak portot a routeren. Kényelmes, de bármelyik eszköz élhet vele."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { cfg.upnpOn }, set: { on in pending = upnpChange(on, cfg) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            Text(tr("Jelenleg nyitott portok (\(cfg.upnp.count))")).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.cyan)
            if cfg.upnp.isEmpty {
                emptyState(cfg.upnpOn ? tr("Most egy program sem nyitott portot.") : tr("Az UPnP ki van kapcsolva."), symbol: "network")
            } else {
                Table(cfg.upnp) {
                    TableColumn(tr("Eszköz")) { m in Text(scanner.deviceName(ip: m.ip) ?? m.ip).fontWeight(.medium) }
                    TableColumn(tr("Program / leírás")) { m in Text(m.name).foregroundStyle(Theme.dim).lineLimit(1) }
                    TableColumn(tr("Protokoll")) { m in Text(m.proto) }.width(70)
                    TableColumn(tr("Külső → belső")) { m in Text("\(m.externalPort) → \(m.internalPort)").monospaced() }.width(130)
                }
            }
        }
    }

    private func upnpChange(_ on: Bool, _ cfg: RouterConfig) -> PendingChange {
        if on {
            return PendingChange(title: tr("Bekapcsolod az UPnP-t?"),
                message: tr("A hálózaton lévő programok ezután maguk nyithatnak portot kifelé."),
                button: tr("Bekapcsolás")) { [scanner] in try await scanner.setUPnP(true) }
        }
        let users = Set(cfg.upnp.compactMap { scanner.deviceName(ip: $0.ip) ?? $0.ip }).sorted().joined(separator: ", ")
        return PendingChange(title: tr("Kikapcsolod az UPnP-t?"),
            message: tr("A most nyitott \(cfg.upnp.count) port bezárul\(users.isEmpty ? "" : " (\(users))"). Az online játék, a torrent vagy a Tailscale közvetlen kapcsolata lassabb lehet, vagy egyes funkciók nem működnek."),
            button: tr("Kikapcsolás"), destructive: true) { [scanner] in try await scanner.setUPnP(false) }
    }

    // MARK: DMZ

    private func dmzTarget(_ cfg: RouterConfig) -> String {
        guard let ip = cfg.dmzIP else { return "–" }
        return scanner.deviceName(ip: ip).map { "\($0), \(ip)" } ?? ip
    }

    private func dmzTab(_ cfg: RouterConfig) -> some View {
        DMZPanel(cfg: cfg, target: dmzTarget(cfg)) { change in pending = change }
            .environmentObject(scanner)
    }

    private func emptyState(_ text: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(Theme.dim)
            Text(text).foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - DMZ panel

private struct DMZPanel: View {
    @EnvironmentObject var scanner: ScanEngine
    let cfg: RouterConfig
    let target: String
    var propose: (PendingChange) -> Void
    @State private var pick: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: cfg.dmzOn ? "shield.lefthalf.filled.slash" : "shield.lefthalf.filled")
                    .font(.system(size: 26)).foregroundStyle(cfg.dmzOn ? Theme.orange : Theme.green)
                VStack(alignment: .leading, spacing: 4) {
                    Text(cfg.dmzOn ? tr("DMZ bekapcsolva: \(target)") : (cfg.dmzBlocked ? tr("A DMZ most nem kapcsolható (porttovábbítás aktív)") : tr("DMZ kikapcsolva")))
                        .font(.system(size: 14, weight: .semibold))
                    Text(tr("A DMZ minden kívülről érkező, máshova nem irányított kapcsolatot egyetlen eszközre küld. Konzoloknál (NAT típus) hasznos lehet, de az eszköz minden nyitott szolgáltatása elérhetővé válik kívülről, ezért csak megbízható, frissített eszközre állítsd."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))

            HStack {
                Picker(tr("Cél eszköz"), selection: $pick) {
                    Text(tr("Válassz…")).tag("")
                    ForEach(candidates, id: \.ip) { d in
                        Text("\(d.displayName) – \(d.ip)\(isFixed(d) ? "" : tr("  (nincs fix IP)"))").tag(d.ip)
                    }
                }
                .frame(maxWidth: 380)
                Button(cfg.dmzOn ? tr("Cél módosítása") : tr("DMZ bekapcsolása")) { propose(enable(pick)) }
                    .disabled(pick.isEmpty || pick == cfg.dmzIP || cfg.dmzBlocked)
                Spacer()
                if cfg.dmzOn {
                    Button(tr("Kikapcsolás"), role: .destructive) { propose(disable()) }
                }
            }
            if !pick.isEmpty, let d = scanner.devices.first(where: { $0.ip == pick }), !isFixed(d) {
                Label(tr("Ennek az eszköznek nincs fix IP-je: ha később másik címet kap, a DMZ egy másik eszközre mutathat. Előbb állíts be neki fix IP-t."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.orange)
            }
        }
        .onAppear { pick = cfg.dmzIP ?? "" }
    }

    private var candidates: [NetworkDevice] {
        scanner.devices.filter { $0.isOnline && !$0.isGateway && $0.ip.hasPrefix(cfg.lanPrefix) }
            .sorted { $0.nameSort < $1.nameSort }
    }
    private func isFixed(_ d: NetworkDevice) -> Bool { cfg.leases.contains { $0.mac == d.mac && $0.ip == d.ip } }

    private func enable(_ ip: String) -> PendingChange {
        let n = scanner.deviceName(ip: ip) ?? ip
        return PendingChange(title: cfg.dmzOn ? tr("Átállítod a DMZ-t?") : tr("Bekapcsolod a DMZ-t?"),
            message: tr("\(cfg.dmzOn ? tr("Régi cél: \(target)\nÚj cél: ") : tr("Cél: "))\(n) (\(ip))\n\nMinden kívülről érkező kapcsolat, amire nincs külön szabály, erre az eszközre kerül. A router kb. 15 másodpercig újratölti a tűzfalat."),
            button: cfg.dmzOn ? tr("Átállítás") : tr("Bekapcsolás"), destructive: true) { [scanner] in try await scanner.setDMZ(ip) }
    }

    private func disable() -> PendingChange {
        PendingChange(title: tr("Kikapcsolod a DMZ-t?"),
            message: tr("\(target) ezután nem kap meg minden kívülről jövő kapcsolatot. Ha a konzol NAT típusa romlik, porttovábbítással vagy UPnP-vel pótolható."),
            button: tr("DMZ kikapcsolása"), destructive: true) { [scanner] in try await scanner.setDMZ(nil) }
    }
}

// MARK: - Fix IP űrlap

struct LeaseDraft: Identifiable {
    let id = UUID()
    var old: StaticLease?
    var mac: String
    var ip: String
    var name: String
}

struct StaticIPForm: View {
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss
    @State var draft: LeaseDraft
    var propose: (PendingChange) -> Void
    @State private var hostPart = ""

    private var cfg: RouterConfig { scanner.routerConfig ?? RouterConfig() }
    private var prefix: String { cfg.lanPrefix }
    private var ip: String { prefix + hostPart.trimmingCharacters(in: .whitespaces) }

    private var devicesForPicker: [NetworkDevice] {
        scanner.devices.filter { !$0.mac.isEmpty && !$0.isGateway }
            .filter { d in draft.old?.mac == d.mac || !cfg.leases.contains { $0.mac == d.mac } }
            .sorted { $0.nameSort < $1.nameSort }
    }

    private var problems: [String] {
        var p: [String] = []
        if draft.mac.isEmpty { p.append(tr("Válassz eszközt.")) }
        guard let n = Int(hostPart.trimmingCharacters(in: .whitespaces)), (2...254).contains(n) else {
            p.append(tr("Az IP utolsó száma 2 és 254 között legyen.")); return p
        }
        if ip == scanner.info?.gateway { p.append(tr("Ez a router saját címe.")) }
        if let other = cfg.leases.first(where: { $0.ip == ip && $0.mac != draft.mac }) {
            p.append(tr("Ezt a címet már \(scanner.deviceName(mac: other.mac) ?? other.name) kapja fixen."))
        }
        return p
    }

    private var warning: String? {
        if let d = scanner.devices.first(where: { $0.ip == ip && $0.mac != draft.mac && $0.isOnline }) {
            return tr("Ezt a címet most \(d.displayName) használja. Ő a következő újracsatlakozáskor másikat kap, addig ütközhetnek.")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.old == nil ? tr("Fix IP hozzáadása") : tr("Fix IP módosítása")).font(.system(size: 16, weight: .bold))
            Form {
                Picker(tr("Eszköz"), selection: $draft.mac) {
                    Text(tr("Válassz…")).tag("")
                    ForEach(devicesForPicker, id: \.mac) { d in
                        Text("\(d.displayName) – \(d.isOnline ? d.ip : tr("offline"))").tag(d.mac)
                    }
                }
                .disabled(draft.old != nil)
                .onChange(of: draft.mac) { _, mac in
                    guard draft.old == nil, let d = scanner.devices.first(where: { $0.mac == mac }) else { return }
                    if d.ip.hasPrefix(prefix) { hostPart = String(d.ip.dropFirst(prefix.count)) }
                    draft.name = d.displayName
                }
                HStack(spacing: 2) {
                    Text(tr("IP-cím"))
                    Spacer()
                    Text(prefix).monospaced().foregroundStyle(Theme.dim)
                    TextField("", text: $hostPart).monospaced().frame(width: 50).multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                }
                TextField(tr("Név a routerben"), text: $draft.name)
                if !draft.mac.isEmpty {
                    LabeledContent("MAC", value: draft.mac.uppercased()).monospaced()
                }
            }
            .formStyle(.grouped)

            if let d = scanner.devices.first(where: { $0.mac == draft.mac }), d.isRandomMAC {
                Label(tr("Ez az eszköz privát (véletlenszerű) MAC-címet használ. Ha a telefon ezt hálózatonként vagy időnként cseréli, a fix IP nem fog érvényesülni. iPhone-on: Beállítások › Wi-Fi › (i) › Privát Wi-Fi-cím: Ki vagy Rögzített."),
                      systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.orange)
            }
            if let warning { Label(warning, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.orange) }
            ForEach(problems, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(.red) }

            HStack {
                Spacer()
                Button(tr("Mégse")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Mentés…")) {
                    let d = draft, ip = ip
                    let name = scanner.deviceName(mac: d.mac) ?? d.name
                    var msg = tr("\(name) mindig ezt a címet kapja: \(ip)")
                    if let old = d.old, old.ip != ip { msg = "\(name): \(old.ip) → \(ip)" }
                    msg += tr("\n\nAz eszköz a következő újracsatlakozáskor (vagy a címbérlet megújításakor) kapja meg. Ha porttovábbítás vagy DMZ mutatott a régi címre, azt is át kell állítani.")
                    propose(PendingChange(title: d.old == nil ? tr("Beállítod a fix IP-t?") : tr("Módosítod a fix IP-t?"),
                                          message: msg, button: tr("Mentés a routerben")) { [scanner] in
                        try await scanner.setStaticIP(mac: d.mac, ip: ip, name: d.name.isEmpty ? name : d.name, replacing: d.old)
                    })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty || (draft.old?.ip == ip && draft.old?.name == draft.name))
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onAppear {
            if draft.ip.hasPrefix(prefix) { hostPart = String(draft.ip.dropFirst(prefix.count)) }
        }
    }
}

// MARK: - Porttovábbítás űrlap

struct PortForwardForm: View {
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss
    var propose: (PendingChange) -> Void
    @State private var name = ""
    @State private var proto = "TCP"
    @State private var external = ""
    @State private var targetMAC = ""
    @State private var internalPort = ""

    private var cfg: RouterConfig { scanner.routerConfig ?? RouterConfig() }
    private var target: NetworkDevice? { scanner.devices.first { $0.mac == targetMAC } }
    private var targetIP: String {
        // a fix IP-t használjuk, ha van; különben a mostanit
        cfg.leases.first { $0.mac == targetMAC }?.ip ?? target?.ip ?? ""
    }

    private static let presets: [(String, String, String)] = [
        (tr("Minecraft"), "TCP", "25565"), (tr("Plex"), "TCP", "32400"), ("HTTP", "TCP", "80"), ("HTTPS", "TCP", "443"),
        ("SSH", "TCP", "22"), (tr("Távoli asztal"), "TCP", "3389"), (tr("WireGuard"), "UDP", "51820"),
    ]

    private func port(_ s: String) -> Int? { Int(s.trimmingCharacters(in: .whitespaces)).flatMap { (1...65535).contains($0) ? $0 : nil } }

    private var problems: [String] {
        var p: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { p.append(tr("Adj nevet a szabálynak.")) }
        if port(external) == nil { p.append(tr("A külső port 1 és 65535 közötti szám legyen.")) }
        if port(internalPort.isEmpty ? external : internalPort) == nil { p.append(tr("A belső port 1 és 65535 közötti szám legyen.")) }
        if targetMAC.isEmpty { p.append(tr("Válassz cél eszközt.")) }
        if let e = port(external), cfg.forwards.contains(where: { Int($0.externalPort) == e && ($0.proto == proto || $0.proto == "ALL" || proto == "ALL") }) {
            p.append(tr("Erre a külső portra már van szabály."))
        }
        return p
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("Új porttovábbítás")).font(.system(size: 16, weight: .bold))
                Spacer()
                Menu(tr("Gyakori")) {
                    ForEach(Self.presets, id: \.0) { p in
                        Button("\(p.0) (\(p.1) \(p.2))") { name = p.0; proto = p.1; external = p.2; internalPort = p.2 }
                    }
                }
                .fixedSize()
            }
            Form {
                TextField(tr("Név"), text: $name)
                Picker(tr("Protokoll"), selection: $proto) {
                    Text("TCP").tag("TCP"); Text("UDP").tag("UDP"); Text("TCP + UDP").tag("ALL")
                }
                TextField(tr("Külső port"), text: $external).monospaced()
                Picker(tr("Cél eszköz"), selection: $targetMAC) {
                    Text(tr("Válassz…")).tag("")
                    ForEach(scanner.devices.filter { $0.isOnline && !$0.isGateway && !$0.mac.isEmpty }
                        .sorted { $0.nameSort < $1.nameSort }, id: \.mac) { d in
                        Text("\(d.displayName) – \(d.ip)").tag(d.mac)
                    }
                }
                TextField(tr("Belső port"), text: $internalPort, prompt: Text(external.isEmpty ? tr("ugyanaz") : external)).monospaced()
            }
            .formStyle(.grouped)

            if !targetMAC.isEmpty, !cfg.leases.contains(where: { $0.mac == targetMAC }) {
                Label(tr("A cél eszköznek nincs fix IP-je: ha később másik címet kap, a szabály rossz eszközre mutat. Javasolt előbb fix IP-t adni neki."),
                      systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.orange)
            }
            ForEach(problems, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(.red) }

            HStack {
                Spacer()
                Button(tr("Mégse")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Mentés…")) {
                    let f = PortForward(name: name.trimmingCharacters(in: .whitespaces), proto: proto,
                                        externalPort: String(port(external) ?? 0), ip: targetIP,
                                        internalPort: String(port(internalPort.isEmpty ? external : internalPort) ?? 0))
                    let n = target?.displayName ?? targetIP
                    propose(PendingChange(title: tr("Létrehozod a porttovábbítást?"),
                        message: tr("\(f.name): kívülről \(f.protoLabel) \(f.externalPort) → \(n) (\(f.ip)):\(f.internalPort)\n\nEzen a porton az eszköz elérhető lesz az internet felől (ha a szolgáltató nyilvános IP-t ad). Csak olyan szolgáltatást nyiss ki, ami jelszóval védett és frissített."),
                        button: tr("Létrehozás")) { [scanner] in try await scanner.addPortForward(f) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
    }
}


struct FirmwareCheck {
    var needUpdate: Bool
    var version: String
    var buildTime: String
    var size: Double?
    var changelog: String
}

// MARK: - QoS

private struct QoSPanel: View {
    @EnvironmentObject var scanner: ScanEngine
    let cfg: RouterConfig
    var propose: (PendingChange) -> Void
    @State private var up = ""
    @State private var down = ""

    private func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 24))
                    .foregroundStyle(cfg.qosOn ? Theme.green : Theme.dim)
                VStack(alignment: .leading, spacing: 4) {
                    Text(cfg.qosOn ? tr("QoS bekapcsolva") : tr("QoS kikapcsolva")).font(.system(size: 14, weight: .semibold))
                    Text(tr("A router a megadott sávszélességen belül osztja el a forgalmat, hogy egy nagy letöltés ne fojtsa meg a videóhívást vagy a játékot. Ehhez tudnia kell az internet valós sebességét: ha túl kicsire állítod, mindenkinek lassabb lesz a net; 5G-n a sebesség ingadozik, ezért a mért érték kb. 80–90%-át érdemes megadni."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(tr("Letöltés")).foregroundStyle(Theme.dim)
                    TextField("", text: $down).frame(width: 90).textFieldStyle(.roundedBorder).monospacedDigit()
                    Text(tr("Mbit/s")).foregroundStyle(Theme.dim)
                    if let m = measured.down { Text(tr("eddigi csúcs: \(Int(m)) Mbit/s")).font(.system(size: 11)).foregroundStyle(Theme.dim) }
                }
                GridRow {
                    Text(tr("Feltöltés")).foregroundStyle(Theme.dim)
                    TextField("", text: $up).frame(width: 90).textFieldStyle(.roundedBorder).monospacedDigit()
                    Text(tr("Mbit/s")).foregroundStyle(Theme.dim)
                    if let m = measured.up { Text(tr("eddigi csúcs: \(Int(m)) Mbit/s")).font(.system(size: 11)).foregroundStyle(Theme.dim) }
                }
            }
            if let p = problem, !(up.isEmpty && down.isEmpty) { Text(p).font(.system(size: 12)).foregroundStyle(.red) }

            HStack {
                if measured.down != nil {
                    Button(tr("Javasolt érték (csúcs 85%-a)")) {
                        if let d = measured.down { down = String(Int(d * 0.85)) }
                        if let u = measured.up { up = String(Int(u * 0.85)) }
                    }
                    .controlSize(.small)
                }
                Spacer()
                if cfg.qosOn {
                    Button(tr("Sebesség mentése")) { propose(change(on: true)) }
                        .disabled(problem != nil || (num(up) == cfg.qosUpMbps && num(down) == cfg.qosDownMbps))
                    Button(tr("QoS kikapcsolása"), role: .destructive) { propose(change(on: false)) }
                } else {
                    Button(tr("QoS bekapcsolása")) { propose(change(on: true)) }.disabled(problem != nil)
                }
            }
        }
        .onAppear {
            up = cfg.qosUpMbps > 0 ? String(format: "%g", cfg.qosUpMbps) : ""
            down = cfg.qosDownMbps > 0 ? String(format: "%g", cfg.qosDownMbps) : ""
        }
    }

    private var measured: (down: Double?, up: Double?) {
        let st = scanner.routerStatus
        return (st?.wanMaxDown.map { $0 * 8 / 1_000_000 }, st?.wanMaxUp.map { $0 * 8 / 1_000_000 })
    }

    private var problem: String? {
        guard let u = num(up), let d = num(down) else { return tr("Add meg a le- és feltöltési sebességet.") }
        if !(8...2048).contains(d) { return tr("A letöltés 8 és 2048 Mbit/s között legyen.") }
        if !(0.01...1024).contains(u) { return tr("A feltöltés 0,01 és 1024 Mbit/s között legyen.") }
        return nil
    }

    private func change(on: Bool) -> PendingChange {
        if !on {
            return PendingChange(title: tr("Kikapcsolod a QoS-t?"), message: tr("A router ezután nem osztja el a sávszélességet, minden eszköz annyit használ, amennyit tud."),
                                 button: tr("Kikapcsolás"), destructive: true) { [scanner] in
                try await scanner.setQoS(on: false, upMbps: nil, downMbps: nil)
            }
        }
        let u = num(up) ?? 0, d = num(down) ?? 0
        return PendingChange(title: cfg.qosOn ? tr("Menti az új sebességet?") : tr("Bekapcsolod a QoS-t?"),
            message: tr("Letöltés: \(String(format: "%g", d)) Mbit/s\nFeltöltés: \(String(format: "%g", u)) Mbit/s\n\nA router ennél többet nem enged át összesen. Ha a net lassabbnak tűnik, emeld meg vagy kapcsold ki."),
            button: cfg.qosOn ? tr("Mentés") : tr("Bekapcsolás")) { [scanner] in
            try await scanner.setQoS(on: true, upMbps: u, downMbps: d)
        }
    }
}

// MARK: - Rendszer: firmware, napló, újraindítás

private struct SystemPanel: View {
    @EnvironmentObject var scanner: ScanEngine
    var propose: (PendingChange) -> Void
    @State private var checking = false
    @State private var check: FirmwareCheck?
    @State private var checkError: String?
    @State private var logBusy = false
    @State private var logResult: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section(tr("Firmware"), symbol: "cpu") {
                    HStack {
                        Text(tr("Jelenlegi verzió")).foregroundStyle(Theme.dim)
                        Spacer()
                        Text(scanner.routerStatus?.firmware ?? "–").monospaced()
                    }
                    if let c = check {
                        if c.needUpdate {
                            Label(tr("Új verzió érhető el: \(c.version)\(c.buildTime.isEmpty ? "" : " (\(c.buildTime))")\(c.size.map { ", \(Fmt.bytes($0))" } ?? "")"),
                                  systemImage: "arrow.down.circle.fill").foregroundStyle(Theme.orange)
                            if !c.changelog.isEmpty { Text(c.changelog).font(.system(size: 11.5)).foregroundStyle(Theme.dim) }
                            Text(tr("A frissítést a router saját felülete végzi (letöltés, ellenőrzés, telepítés, haladásjelzés). A gomb azt nyitja meg a böngészőben; ott jelentkezz be. Frissítés közben a hálózat kb. 5–10 percig nem működik, és a routert nem szabad áramtalanítani."))
                                .font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                            Button(tr("Frissítési oldal megnyitása")) {
                                if let gw = scanner.info?.gateway, let u = URL(string: "http://\(gw)/cgi-bin/luci/web/prosetting/upgrade") {
                                    NSWorkspace.shared.open(u)
                                }
                            }
                        } else {
                            Label(tr("Naprakész, nincs újabb verzió."), systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green)
                        }
                    }
                    if let checkError { Label(checkError, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.system(size: 12)) }
                    HStack {
                        Text(tr("A keresés a router felől a Xiaomi frissítési szerveréhez fordul.")).font(.system(size: 11)).foregroundStyle(Theme.dim)
                        Spacer()
                        Button(checking ? tr("Keresés…") : tr("Frissítés keresése")) {
                            checking = true; checkError = nil
                            Task {
                                do { check = try await scanner.checkFirmware() } catch { checkError = error.localizedDescription }
                                checking = false
                            }
                        }
                        .disabled(checking)
                    }
                }

                section(tr("Napló"), symbol: "doc.text.magnifyingglass") {
                    Text(tr("A router elkészíti a rendszernaplóját (.tar.gz), az app letölti a Letöltések mappába. Hibakereséshez vagy ügyfélszolgálatnak hasznos; nem küld semmit a Xiaominak."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    HStack {
                        if let logResult { Text(logResult).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(2) }
                        Spacer()
                        Button(logBusy ? tr("Készül…") : tr("Napló letöltése")) {
                            logBusy = true; logResult = nil
                            Task {
                                do {
                                    let url = try await scanner.downloadRouterLog()
                                    logResult = tr("Mentve: \(url.lastPathComponent)")
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                } catch { logResult = error.localizedDescription }
                                logBusy = false
                            }
                        }
                        .disabled(logBusy)
                    }
                }

                section(tr("Újraindítás"), symbol: "power") {
                    Text(tr("Újraindítás alatt (kb. 1–3 perc) az egész lakásban nincs internet és WiFi, minden eszköz lecsatlakozik, a mobilnet újra felépül. A beállítások megmaradnak."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    HStack {
                        Text(tr("Online most: \(scanner.devices.filter { $0.isOnline && !$0.isGateway }.count) eszköz")).font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                        Spacer()
                        Button(tr("Router újraindítása…"), role: .destructive) {
                            propose(PendingChange(title: tr("Újraindítod a routert?"),
                                message: tr("Kb. 1–3 percig nem lesz internet és WiFi; minden eszköz (\(scanner.devices.filter { $0.isOnline && !$0.isGateway }.count) online) lecsatlakozik, a futó videók, hívások, letöltések megszakadnak."),
                                button: tr("Újraindítás most"), destructive: true, done: tr("A router újraindul.")) { [scanner] in
                                try await scanner.rebootRouter()
                            })
                        }
                    }
                }
            }
        }
    }

    private func section<C: View>(_ title: String, symbol: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.cyan)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}
