import Foundation
import SwiftUI

@MainActor
final class ScanEngine: ObservableObject {
    @Published private(set) var devices: [NetworkDevice] = []
    @Published private(set) var info: InterfaceInfo?
    @Published private(set) var isScanning = false
    @Published private(set) var status = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastScan: Date?
    @Published private(set) var vendorCount = 0
    /// Igaz, ha a rendszer elrejtette az ARP-táblát (nincs Helyi hálózat engedély).
    @Published private(set) var arpHidden = false
    @Published var routerState: RouterState = .unknown
    @Published var routerModel: String?
    @Published var mobile: MobileInfo?
    @Published var routerStatus: RouterStatus?
    @Published var wanHistory: [TrafficSample] = []
    @Published var wifi: [WifiNetwork] = []
    @Published var lanPorts: [Bool] = []
    @Published var lanPortMax: [String] = []      // a router szerint a port legnagyobb sebessége, pl. "1G"
    @Published var routerHardware: String?
    @Published var meshNodes: [MeshNode] = []
    var wifiFetched = Date.distantPast
    var wifiBSD = 0
    @Published var routerConfig: RouterConfig?
    @Published var smsList: [SMSMessage] = []
    @Published var smsBoxCount: Int?
    @Published var dataPlan: DataPlan?
    var smsFetched = Date.distantPast
    /// Amíg a helykereső fut, ő kérdezi a mobiljelet (a router egy lekérdezésre 3–6 mp-et vár, ne versenyezzenek).
    var varioActive = false
    /// Egymás utáni sikertelen router-frissítések száma (egy-két kimaradás még nem bontja a kapcsolatot).
    var routerFailStreak = 0
    /// Újraindítás alatt igaz: ilyenkor a saját visszacsatlakozó folyamata dolgozik.
    var routerRebooting = false
    private var lastErrorRetry = Date.distantPast
    /// eszköz id → utolsó ~2 perc forgalma (bájt/s, le+fel)
    @Published var trafficHistory: [String: [Double]] = [:]
    var routerTimer: Timer?
    var routerPolling = false
    var simInfo: [String: Any]?
    var simFetched = Date.distantPast
    var router: XiaomiRouter?
    @Published var autoRefreshMinutes: Int = 2 { didSet { scheduleTimer() } }

    private var known: [String: KnownDevice] = [:]
    private var timer: Timer?
    private let storeKey = "knownDevices.v1"
    private let oui = OUIDatabase.shared

    var online: [NetworkDevice] { devices.filter(\.isOnline) }
    var gateway: NetworkDevice? { devices.first(where: \.isGateway) }

    init() {
        loadKnown()
        vendorCount = oui.count
        scheduleTimer()
        routerTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pollRouter() }
        }
        Task { await scan() }
    }

    /// 5 másodpercenként: forgalom és 5G adatok a routerből (teljes szkennelés nélkül).
    func pollRouter() async {
        guard !isScanning, !routerPolling else { return }
        switch routerState {
        case .connected: break
        case .error(let m):
            // újraindítás alatt a saját visszacsatlakozó folyamata dolgozik (félig induló routerbe ne lépjünk be)
            _ = m
            if routerRebooting { return }
            // átmeneti hiba után magától újrapróbálja (15 mp-enként), ha van elmentett jelszó
            guard Date().timeIntervalSince(lastErrorRetry) > 15,
                  let gw = info?.gateway, Keychain.load(account: gw) != nil else { return }
            lastErrorRetry = Date()
        default: return
        }
        routerPolling = true
        defer { routerPolling = false }
        await refreshRouterData(persist: false)
    }

    private func scheduleTimer() {
        timer?.invalidate()
        guard autoRefreshMinutes > 0 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Double(autoRefreshMinutes) * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.scan() }
        }
    }

    // MARK: Szkennelés

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        progress = 0
        defer { isScanning = false; status = "" }

        status = tr("Hálózat felderítése…")
        guard let info = await NetworkProbe.interfaceInfo() else {
            status = tr("Nincs aktív hálózati kapcsolat")
            return
        }
        self.info = info
        LocalNetworkPermission.trigger(host: info.gateway)

        let hosts = NetworkProbe.hostRange(ip: info.ip, mask: info.netmask)
        status = tr("\(hosts.count) cím pingelése…")
        let pings = await NetworkProbe.pingSweep(hosts) { p in
            Task { @MainActor [weak self] in self?.progress = max(self?.progress ?? 0, p) }
        }

        status = tr("ARP tábla olvasása…")
        let arp = await NetworkProbe.arpTable()

        let now = Date()
        let knownBefore = Set(known.keys)
        let net = (IPv4.parse(info.ip) ?? 0) & (IPv4.parse(info.netmask) ?? 0)
        let mask = IPv4.parse(info.netmask) ?? 0
        var byIP: [String: NetworkDevice] = [:]

        for e in arp {
            guard let ipv = IPv4.parse(e.ip), ipv & mask == net, e.ip != info.ip else { continue }
            // Ugyanaz az IP több interfészen: az elsődlegeset tartjuk meg.
            if let existing = byIP[e.ip], existing.interface == info.name { continue }
            let k = known[e.mac]
            byIP[e.ip] = NetworkDevice(
                ip: e.ip, mac: e.mac, interface: e.interface,
                vendor: oui.vendor(for: e.mac) ?? k?.vendor,
                hostname: k?.hostname, mdnsName: k?.mdnsName, netbiosName: k?.netbiosName,
                routerName: k?.routerName,
                latencyMs: pings[e.ip],
                isGateway: e.ip == info.gateway,
                firstSeen: k?.firstSeen ?? now, lastSeen: now,
                customName: k?.customName)
        }

        // Pingre válaszolt, de nincs az ARP-táblában (pl. nincs Helyi hálózat engedély): MAC nélkül
        arpHidden = arp.isEmpty && !pings.isEmpty
        for (ip, ms) in pings where byIP[ip] == nil {
            byIP[ip] = NetworkDevice(
                ip: ip, mac: "", interface: info.name,
                latencyMs: ms, isGateway: ip == info.gateway,
                firstSeen: now, lastSeen: now)
        }

        // Saját gép
        let selfKnown = known[info.mac]
        byIP[info.ip] = NetworkDevice(
            ip: info.ip, mac: info.mac, interface: info.name,
            vendor: oui.vendor(for: info.mac), hostname: SystemInfo.computerName,
            connection: ConnectionType.currentMac(interface: info.name),
            latencyMs: 0, isSelf: true,
            firstSeen: selfKnown?.firstSeen ?? now, lastSeen: now,
            customName: selfKnown?.customName)

        var list = Array(byIP.values)
        let onlineMACs = Set(list.map(\.mac))

        // Korábban látott, most nem elérhető eszközök
        for k in known.values where !onlineMACs.contains(k.mac) {
            list.append(NetworkDevice(
                ip: k.lastIP, mac: k.mac, interface: info.name,
                vendor: k.vendor ?? oui.vendor(for: k.mac),
                hostname: k.hostname, mdnsName: k.mdnsName, netbiosName: k.netbiosName,
                routerName: k.routerName,
                isOnline: false, firstSeen: k.firstSeen, lastSeen: k.lastSeen, customName: k.customName))
        }

        devices = list.sorted { $0.ipSortKey < $1.ipSortKey }
        for i in devices.indices { devices[i].customKind = known[devices[i].mac]?.customKind }
        // most először látott eszközök (az első szkennelésnél még nincs viszonyítási alap)
        let newcomers = knownBefore.isEmpty ? [] : Set(devices.filter {
            $0.isOnline && !$0.isSelf && !$0.mac.isEmpty && !knownBefore.contains($0.mac)
        }.map(\.mac))
        for d in devices where d.isOnline { remember(d) }
        saveKnown()
        lastScan = now

        status = tr("Router lekérdezése…")
        await refreshRouterData()

        status = tr("Eszköznevek feloldása…")
        await resolveNames()
        saveKnown()

        if !newcomers.isEmpty, AppSettings.notifyNewDevices {
            Notifier.shared.newDevices(devices.filter { newcomers.contains($0.mac) })
        }
    }

    private func resolveNames() async {
        let targets = devices.filter { $0.isOnline && !$0.isSelf }.map { ($0.id, $0.ip) }
        await withTaskGroup(of: (String, NameResult).self) { group in
            var it = targets.makeIterator()
            func add() {
                guard let (id, ip) = it.next() else { return }
                group.addTask { (id, await NetworkProbe.resolveNames(ip: ip)) }
            }
            for _ in 0..<24 { add() }
            while let (id, names) = await group.next() {
                if let i = devices.firstIndex(where: { $0.id == id }) {
                    if let h = names.hostname { devices[i].hostname = h }
                    if let m = names.mdns { devices[i].mdnsName = m }
                    if let n = names.netbios { devices[i].netbiosName = n }
                    remember(devices[i])
                }
                add()
            }
        }
    }

    // MARK: Műveletek

    func rename(_ device: NetworkDevice, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let i = devices.firstIndex(where: { $0.id == device.id }) else { return }
        devices[i].customName = trimmed.isEmpty ? nil : trimmed
        remember(devices[i])
        saveKnown()
    }

    /// Kézi eszköztípus (ikon) beállítása; nil = automatikus felismerés.
    func setKind(_ device: NetworkDevice, _ kind: DeviceKind?) {
        guard let i = devices.firstIndex(where: { $0.id == device.id }) else { return }
        devices[i].customKind = kind
        remember(devices[i])
        saveKnown()
    }

    func forget(_ device: NetworkDevice) {
        known[device.mac] = nil
        devices.removeAll { $0.id == device.id && !$0.isOnline }
        saveKnown()
    }

    func forgetOffline() {
        for d in devices where !d.isOnline { known[d.mac] = nil }
        devices.removeAll { !$0.isOnline }
        saveKnown()
    }

    func repingDevice(_ device: NetworkDevice) async {
        let t = await NetworkProbe.ping(device.ip)
        if let i = devices.firstIndex(where: { $0.id == device.id }) { devices[i].latencyMs = t }
    }

    func updateVendorDatabase() async -> String {
        do {
            try await oui.update()
            vendorCount = oui.count
            for i in devices.indices { devices[i].vendor = oui.vendor(for: devices[i].mac) ?? devices[i].vendor }
            return tr("Gyártói adatbázis frissítve (\(vendorCount) bejegyzés).")
        } catch {
            return tr("Nem sikerült letölteni: \(error.localizedDescription)")
        }
    }

    // MARK: Tárolás

    func rememberPublic(_ d: NetworkDevice) { remember(d); saveKnown() }

    private func remember(_ d: NetworkDevice) {
        guard !d.mac.isEmpty else { return }
        var k = known[d.mac] ?? KnownDevice(mac: d.mac, lastIP: d.ip, firstSeen: d.firstSeen, lastSeen: d.lastSeen)
        k.lastIP = d.ip
        k.lastSeen = max(k.lastSeen, d.lastSeen)
        k.customName = d.customName
        k.hostname = d.hostname ?? k.hostname
        k.mdnsName = d.mdnsName ?? k.mdnsName
        k.netbiosName = d.netbiosName ?? k.netbiosName
        k.routerName = d.routerName ?? k.routerName
        k.customKind = d.customKind
        k.vendor = d.vendor ?? k.vendor
        known[d.mac] = k
    }

    private func loadKnown() {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([KnownDevice].self, from: data) else { return }
        known = Dictionary(list.map { ($0.mac, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func saveKnown() {
        if let data = try? JSONEncoder().encode(Array(known.values)) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }
}

// MARK: - Router integráció (WiFi sáv, nevek)

enum RouterState: Equatable {
    case unknown, notSupported, needsLogin, connected(Int), error(String)

    var text: String {
        switch self {
        case .unknown: return tr("Ellenőrzés…")
        case .notSupported: return tr("Nem támogatott router (csak Xiaomi/MiWiFi alapú)")
        case .needsLogin: return tr("Jelentkezz be a WiFi sávok megjelenítéséhez")
        case .connected(let n): return tr("Kapcsolódva · \(n) eszköz a routerben")
        case .error(let m): return m
        }
    }
}

extension ScanEngine {
    func refreshRouterData(persist: Bool = true) async {
        guard let info, let gw = info.gateway else { return }
        if router?.host != gw {
            guard let ri = await XiaomiRouter.probe(host: gw) else {
                routerState = .notSupported
                return
            }
            routerModel = ri.displayName ?? ri.routername
            router = XiaomiRouter(host: gw)
        }
        guard let router else { return }
        guard let pw = Keychain.load(account: gw) else {
            routerState = .needsLogin
            return
        }
        do {
            if !(await router.isLoggedIn) { try await router.login(password: pw, ownMAC: info.mac) }
            let list: [RouterDeviceInfo]
            do {
                list = try await router.deviceList()
            } catch {
                try await router.login(password: pw, ownMAC: info.mac)   // lejárt token
                list = try await router.deviceList()
            }
            applyRouter(list, info: info, persist: persist)
            routerFailStreak = 0
            routerState = .connected(list.count)
            await fetchRouterExtras(router)
        } catch XiaomiRouter.RouterError.badPassword(let m) {
            Keychain.delete(account: gw)   // ne próbálkozzon újra rossz jelszóval (kizárás veszélye)
            routerState = .error(m)
        } catch {
            // a router néha lassú (pl. a mobiljel lekérdezése 3–6 mp): egy-két kimaradásnál a kapcsolat marad
            routerFailStreak += 1
            if case .connected = routerState, routerFailStreak < 4 { return }
            routerState = .error(tr("A router most nem válaszol (\(error.localizedDescription)). Újrapróbálom…"))
        }
    }



    /// Egyszeri, csak olvasó felderítés (a router webes felületének olvasó hívásai). Semmit nem módosít.
    static let probePaths = [
        "misystem/messages", "misystem/qos_info", "misystem/sys_time", "misystem/router_name", "misystem/web_access_info",
        "misystem/smartvpn_info", "misystem/mi_vpn_info", "misystem/get_ps_map", "misystem/get_ps_service", "misystem/sys_log",
        "xqdtcustom/check_sim_status", "xqdtcustom/get_ntp_server", "xqdtcustom/newstatus", "xqdtcustom/time_mode",
        "xqdtcustom/wifi_display", "xqdtcustom/query_ban_login_status",
        "xqmobile/get_apn_info", "xqmobile/get_auto_pin", "xqmobile/get_cellular_band_list", "xqmobile/get_data_plan_info",
        "xqmobile/get_data_usage_info", "xqmobile/get_mobile_net_cfg", "xqmobile/get_mobile_net_info", "xqmobile/get_msg_forward",
        "xqmobile/get_msgbox_count", "xqmobile/get_multiwan_basic_info", "xqmobile/get_search_net_mode",
        "xqmobile/get_wifi_avoidence", "xqmobile/check_sim_status",
        "xqnetwork/dmz", "xqnetwork/ddns", "xqnetwork/get_ipv6_firewall", "xqnetwork/get_lan6_v2",
        "xqnetwork/get_multiwan_basic_info", "xqnetwork/get_multiwan_dev_list", "xqnetwork/get_multiwan_dev_policies",
        "xqnetwork/get_nfc_info", "xqnetwork/get_son_backhaul_mode", "xqnetwork/get_wan_port_status", "xqnetwork/get_wps_info",
        "xqnetwork/ipv6_status", "xqnetwork/lan_dhcp", "xqnetwork/lan_info", "xqnetwork/macbind_info",
        "xqnetwork/pppoe_status", "xqnetwork/wan_info",
        "xqsystem/dmz", "xqsystem/portforward", "xqsystem/upnp", "xqsystem/vpn", "xqsystem/vpn_status", "xqsystem/wps_status",
        "xqsystem/get_access_force_https", "xqsystem/get_alg_rules", "xqsystem/get_dos_firewall",
        "xqsystem/get_firewall_enable", "xqsystem/get_ipfilter_info", "xqsystem/get_macfilter_info", "xqsystem/get_pt_rules",
        "xqsystem/get_vs_rules", "xqsystem/get_wanping_firewall", "xqsystem/country_code", "xqsystem/get_location",
    ]

    private func runProbeOnce(_ router: XiaomiRouter) async {
        let key = "routerProbe.v1.done"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        var lines: [String] = []
        for p in Self.probePaths {
            let r = await router.probe(p)
            lines.append("\(r.status)\t\(r.code.map(String.init) ?? "-")\t\(p)")
        }
        for (name, q) in [("xqsystem/portforward", "?ftype=1"), ("xqsystem/portforward", "?ftype=2")] {
            let r = await router.probe(name, query: q)
            lines.append("\(r.status)\t\(r.code.map(String.init) ?? "-")\t\(name)\(q)")
        }
        let dir = XiaomiRouter.debugDir.appendingPathComponent("probe")
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("_summary.tsv"), atomically: true, encoding: .utf8)
    }

    /// A helykereső hívja folyamatosan: csak a mobiljel.
    func fetchMobileNow() async -> MobileInfo? {
        switch routerState {
        case .connected, .error: break
        default: return nil
        }
        // ha közben elveszett a bejelentkezés, a Keychainben tárolt jelszóval újra belép
        guard let router = try? await loggedInRouter(),
              let net = await router.tryGet("xqdtcustom/get_mobile_net_info", timeout: 12) else { return nil }
        let m = MobileInfo(net: net, sim: simInfo)
        guard m.hasData else { return nil }
        mobile = m
        NetHistory.shared.recordSignal(m)
        return m
    }

    private func fetchRouterExtras(_ router: XiaomiRouter) async {
        NetHistory.shared.gateway = info?.gateway

        // WiFi beállítások és LAN portok: ritkán változnak, percenként elég
        if wifi.isEmpty || Date().timeIntervalSince(wifiFetched) > 60 {
            wifiFetched = Date()
            let diag = await router.tryGet("xqnetwork/wifi_diag_detail_all")
            let detail = await router.tryGet("xqnetwork/wifi_detail_all")
            let parsed = WifiNetwork.parse(diag: diag, detail: detail)
            if let b = detail?["bsd"] { wifiBSD = JSONValue.double(b).map(Int.init) ?? 0 }
            if !parsed.isEmpty { wifi = parsed; ChannelWatch.shared.observe(parsed) }
            if let lan = await router.tryGet("xqnetwork/lan_info"), let links = lan["linkList"] as? [Any] {
                lanPorts = links.map { JSONValue.double($0) == 1 }
            }
            if lanPortMax.isEmpty, let map = await router.tryGet("misystem/get_ps_map"),
               let ports = map["ports"] as? [[String: Any]] {
                lanPortMax = ports.filter { ($0["service"] as? String ?? "LAN") == "LAN" }
                    .map { $0["speed"] as? String ?? "" }
            }
            if let topo = await router.tryGet("misystem/topo_graph"), let g = topo["graph"] as? [String: Any] {
                routerHardware = g["hardware"] as? String
                meshNodes = MeshNode.parse(graph: g)
            }
        }
        // SMS-lista és adatkeret: két percenként (csak olvasás)
        if Date().timeIntervalSince(smsFetched) > 120 {
            smsFetched = Date()
            await refreshSMSAndPlan()
        }
        let net = varioActive ? nil : await router.tryGet("xqdtcustom/get_mobile_net_info")
        if net != nil {
            // a SIM adatai ritkán változnak: elég percenként lekérni
            if simInfo == nil || Date().timeIntervalSince(simFetched) > 60 {
                simInfo = await router.tryGet("xqdtcustom/get_sim_info")
                simFetched = Date()
            }
            let m = MobileInfo(net: net, sim: simInfo)
            if m.hasData { mobile = m; NetHistory.shared.recordSignal(m) }
        }
        if let s = await router.tryGet("misystem/status") {
            let st = RouterStatus(s)
            routerStatus = st
            for i in devices.indices {
                if let t = st.devices[devices[i].mac] {
                    devices[i].totalDown = t.download
                    devices[i].totalUp = t.upload
                    devices[i].maxDown = t.maxDown
                }
            }
            if st.wanDown != nil || st.wanUp != nil {
                wanHistory.append(TrafficSample(time: Date(),
                                                down: (st.wanDown ?? 0) * 8 / 1_000_000,
                                                up: (st.wanUp ?? 0) * 8 / 1_000_000))
                if wanHistory.count > 60 { wanHistory.removeFirst(wanHistory.count - 60) }
            }
        }
    }

    private func applyRouter(_ list: [RouterDeviceInfo], info: InterfaceInfo, persist: Bool) {
        let mask = IPv4.parse(info.netmask) ?? 0
        let net = (IPv4.parse(info.ip) ?? 0) & mask
        let now = Date()
        for r in list {
            let name = NameCleaner.clean(r.name).flatMap { $0.lowercased() == r.mac ? nil : $0 }
            if let i = devices.firstIndex(where: { $0.mac == r.mac }) {
                let changed = devices[i].connection != r.connection || devices[i].routerName != (name ?? devices[i].routerName)
                if let c = r.connection { devices[i].connection = c }
                if let name { devices[i].routerName = name }
                devices[i].routerDown = r.down
                devices[i].routerUp = r.up
                devices[i].onlineSeconds = r.onlineSeconds
                var h = trafficHistory[devices[i].id] ?? []
                h.append((r.down ?? 0) + (r.up ?? 0))
                if h.count > 24 { h.removeFirst(h.count - 24) }
                trafficHistory[devices[i].id] = h
                if !devices[i].isOnline, let ip = r.ip {
                    devices[i].isOnline = true
                    devices[i].ip = ip
                    devices[i].lastSeen = now
                }
                if persist || changed { rememberPublic(devices[i]) }
            } else if let ip = r.ip, let v = IPv4.parse(ip), v & mask == net {
                // A router látja, de pingre/ARP-ra nem válaszolt (pl. alvó telefon)
                devices.append(NetworkDevice(
                    ip: ip, mac: r.mac, interface: info.name,
                    vendor: OUIDatabase.shared.vendor(for: r.mac), routerName: name, connection: r.connection,
                    routerDown: r.down, routerUp: r.up, onlineSeconds: r.onlineSeconds,
                    firstSeen: now, lastSeen: now, customKind: known[r.mac]?.customKind))
                rememberPublic(devices[devices.count - 1])
            }
        }
        devices.sort { $0.ipSortKey < $1.ipSortKey }
    }

    /// Jelszó mentése a Kulcskarikába és bejelentkezés. Hibaüzenetet ad vissza, vagy nil-t.
    func connectRouter(password: String) async -> String? {
        guard let info, let gw = info.gateway else { return tr("Nincs router.") }
        let r = XiaomiRouter(host: gw)
        do {
            try await r.login(password: password, ownMAC: info.mac)
        } catch {
            return error.localizedDescription
        }
        Keychain.save(password, account: gw)
        router = r
        await refreshRouterData()
        return nil
    }

    /// A 2,4 és 5 GHz-es hálózat beállításainak mentése a routerbe (ugyanúgy, ahogy a router webes felülete teszi).
    /// Visszaadja, hány másodpercig tart a radarészlelés (DFS csatornán), ha a router jelzi.
    func applyWifi(_ changed: WifiNetwork) async throws -> Int {
        let router = try await loggedInRouter()
        // mindig friss állapotból indulunk, hogy a másik sáv beállítását ne írjuk felül régi adattal
        let diag = await router.tryGet("xqnetwork/wifi_diag_detail_all")
        let detail = await router.tryGet("xqnetwork/wifi_detail_all")
        let current = WifiNetwork.parse(diag: diag, detail: detail)
        let bsd = detail?["bsd"].flatMap { JSONValue.double($0) }.map(Int.init) ?? wifiBSD
        guard var w24 = current.first(where: { $0.connection == .ghz24 }),
              var w5 = current.first(where: { $0.connection == .ghz5 }) else {
            throw XiaomiRouter.RouterError.rejected(tr("Nem sikerült beolvasni a jelenlegi WiFi beállításokat."))
        }
        ChannelWatch.shared.expectChange([w24.ifname, w5.ifname])
        if changed.connection == .ghz24 { w24 = changed } else if changed.connection == .ghz5 { w5 = changed }
        else { throw XiaomiRouter.RouterError.rejected(tr("Ezt a hálózatot nem lehet innen módosítani.")) }

        let ch2 = Int(w5.formChannel) ?? 0
        let isDFS = w5.enabled && ((ch2 >= 52 && ch2 <= 144) || w5.formBandwidth == "0") ? 1 : 0
        var form: [(String, String)] = [("bsd", String(bsd))]
        for (i, w) in [(1, w24), (2, w5)] {
            form += [("on\(i)", w.enabled ? "1" : "0"), ("ssid\(i)", w.ssid), ("encryption\(i)", w.encryption),
                     ("channel\(i)", w.formChannel), ("bandwidth\(i)", w.formBandwidth),
                     ("hidden\(i)", w.hidden ? "1" : "0"), ("txpwr\(i)", w.txPower ?? "max"),
                     ("pwd\(i)", w.encryption == "none" ? "" : w.password)]
        }
        form.append(("isDFS", String(isDFS)))
        let rsp = try await router.post("xqnetwork/set_all_wifi", form: form)
        if let i = wifi.firstIndex(where: { $0.id == changed.id }) { wifi[i] = changed }
        // a WiFi újraindul; utána frissítjük a valós állapotot
        wifiFetched = Date().addingTimeInterval(-30)
        return JSONValue.double(rsp["cac_time"]).map(Int.init) ?? 0
    }

    /// Bejelentkezett router (lejárt munkamenetnél a Kulcskarikából újra belép).
    func loggedInRouter() async throws -> XiaomiRouter {
        guard let router, let gw = info?.gateway, let mac = info?.mac else { throw XiaomiRouter.RouterError.noPassword }
        if await !router.isLoggedIn {
            guard let pw = Keychain.load(account: gw) else { throw XiaomiRouter.RouterError.noPassword }
            try await router.login(password: pw, ownMAC: mac)
        }
        return router
    }

    func disconnectRouter() {
        if let gw = info?.gateway { Keychain.delete(account: gw) }
        router = nil
        for i in devices.indices where !devices[i].isSelf { devices[i].connection = nil }
        wifi = []; lanPorts = []; lanPortMax = []; meshNodes = []; wifiFetched = .distantPast; routerConfig = nil
        smsList = []; smsBoxCount = nil; dataPlan = nil; smsFetched = .distantPast
        routerState = .needsLogin
    }
}
