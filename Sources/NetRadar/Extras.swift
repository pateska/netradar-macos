import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

// MARK: - Beállítások (UserDefaults kulcsok)

enum AppSettings {
    static let menuBarKey = "showMenuBarIcon"
    static let menuBarSpeedKey = "menuBarShowsSpeed"
    static let notifyNewKey = "notifyNewDevices"
    static let updateCheckKey = "checkForUpdates"
    static let notifyChannelKey = "notifyChannelChange"

    static func register() {
        UserDefaults.standard.register(defaults: [
            menuBarKey: true, menuBarSpeedKey: true, notifyNewKey: true, updateCheckKey: true, notifyChannelKey: true,
        ])
    }

    static var menuBarEnabled: Bool { UserDefaults.standard.bool(forKey: menuBarKey) }
    static var notifyNewDevices: Bool { UserDefaults.standard.bool(forKey: notifyNewKey) }
    static var notifyChannelChange: Bool { UserDefaults.standard.bool(forKey: notifyChannelKey) }
}

// MARK: - Értesítések

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    func setUp() {
        UNUserNotificationCenter.current().delegate = self
        if AppSettings.notifyNewDevices { requestPermission() }
    }

    /// Az engedélyt előre kérjük (indításkor / bekapcsoláskor): a macOS kérdése az Értesítési központba kerül,
    /// és amíg nincs rá válasz, az értesítések nem jelennek meg.
    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Az első értesítés előtt kér engedélyt (a rendszer csak egyszer kérdez).
    func post(id: String, title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.sound = .default
            center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        }
    }

    // akkor is jelenjen meg, ha az app van elöl
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    // kattintásra a főablak jöjjön elő
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { MainWindow.show() }
        completionHandler()
    }

    /// Új eszköz(ök) a hálózaton. Sok egyszerre (pl. első szkennelés más hálózaton): egy összesítő.
    func newDevices(_ list: [NetworkDevice]) {
        guard !list.isEmpty else { return }
        if list.count > 4 {
            post(id: "new-\(UUID().uuidString)", title: tr("\(list.count) új eszköz a hálózaton"),
                 body: list.prefix(6).map(\.displayName).joined(separator: ", ") + "…")
            return
        }
        for d in list {
            var lines = [d.ip]
            if let v = d.vendor { lines.append(v) }
            if d.isRandomMAC { lines.append(tr("privát (változó) MAC-cím")) }
            post(id: "new-\(d.mac)", title: tr("Új eszköz: \(d.displayName)"), body: lines.joined(separator: " · "))
        }
    }
}

// MARK: - Főablak elővétele (a menüsorból vagy értesítésből)

enum MainWindow {
    static var opener: (() -> Void)?

    @MainActor static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            opener?()
        }
    }
}

// MARK: - Indítás bejelentkezéskor

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isEnabled: Bool { status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

// MARK: - Frissítéskereső (GitHub releases)

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let repo = "pateska/netradar-macos"

    struct Release: Equatable { let version: String; let url: URL }

    @Published private(set) var available: Release?
    @Published private(set) var checking = false
    @Published private(set) var message: String?
    private var timer: Timer?
    private let lastCheckKey = "lastUpdateCheck"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Indításkor és 12 óránként, ha be van kapcsolva.
    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.autoCheck() }
        }
        Task { await autoCheck() }
    }

    private func autoCheck() async {
        guard UserDefaults.standard.bool(forKey: AppSettings.updateCheckKey) else { return }
        let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 6 * 3600 || available != nil else { return }
        await check(manual: false)
    }

    func check(manual: Bool = true) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("NetRadar/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
                throw URLError(.badServerResponse)
            }
            UserDefaults.standard.set(Date(), forKey: lastCheckKey)
            let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            if Self.isNewer(v, than: Self.currentVersion) {
                available = Release(version: v, url: page)
                message = tr("Új verzió érhető el: \(v)")
            } else {
                available = nil
                message = manual ? tr("A legfrissebb verziót használod (\(Self.currentVersion)).") : nil
            }
        } catch {
            if manual { message = tr("Nem sikerült ellenőrizni: \(error.localizedDescription)") }
        }
    }

    func openDownload() {
        NSWorkspace.shared.open(available?.url ?? URL(string: "https://github.com/\(Self.repo)/releases/latest")!)
    }

    /// "1.10" > "1.9"; a hiányzó tag 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

// MARK: - Menüsor

struct MenuBarLabel: View {
    @ObservedObject var scanner: ScanEngine
    @ObservedObject var traffic: TrafficMonitor
    @AppStorage(AppSettings.menuBarSpeedKey) private var showSpeed = true

    var body: some View {
        let speed = MenuBarSpeed(scanner: scanner, traffic: traffic)
        HStack(spacing: 4) {
            if let m = scanner.mobile, m.primary.hasData {
                Image(systemName: "cellularbars", variableValue: Double(m.primary.bars) / 4)
            } else {
                Image(systemName: "dot.radiowaves.left.and.right")
            }
            if showSpeed {
                Text("↓\(Fmt.mbit(speed.down))").monospacedDigit()
            }
        }
    }
}

/// Router-forgalom (teljes hálózat), ha be vagyunk jelentkezve; különben ennek a Macnek a forgalma.
struct MenuBarSpeed {
    let down: Double, up: Double, wholeNetwork: Bool
    @MainActor init(scanner: ScanEngine, traffic: TrafficMonitor) {
        if let st = scanner.routerStatus, let d = st.wanDown {
            down = d * 8 / 1_000_000; up = (st.wanUp ?? 0) * 8 / 1_000_000; wholeNetwork = true
        } else {
            down = traffic.down; up = traffic.up; wholeNetwork = false
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var traffic: TrafficMonitor
    @EnvironmentObject var updates: UpdateChecker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let speed = MenuBarSpeed(scanner: scanner, traffic: traffic)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("NetRadar").font(.system(size: 13, weight: .semibold))
                Spacer()
                if let t = scanner.mobile?.linkType {
                    Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.dim)
                }
            }

            if let m = scanner.mobile, m.primary.hasData {
                HStack(spacing: 10) {
                    SignalBars(bars: m.primary.bars, color: m.primary.color).frame(width: 28, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.primary.quality).font(.system(size: 14, weight: .semibold)).foregroundStyle(m.primary.color)
                        Text(signalLine(m)).font(.system(size: 10.5)).foregroundStyle(Theme.dim).monospacedDigit()
                    }
                }
            } else {
                Text(routerLine).font(.system(size: 11)).foregroundStyle(Theme.dim)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(speed.wholeNetwork ? tr("INTERNET · TELJES HÁLÓZAT") : tr("ADATFORGALOM · EZ A MAC"))
                    .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.dim)
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    rate("↓", speed.down, Theme.cyan)
                    rate("↑", speed.up, Theme.green)
                    Text(tr("Mbit/s")).font(.system(size: 10)).foregroundStyle(Theme.dim)
                }
            }

            Divider()
            row(tr("Online eszközök"), "\(scanner.online.count)")
            let fresh = scanner.online.filter(\.isNew).count
            if fresh > 0 { row(tr("Új (24 órán belül)"), "\(fresh)") }
            if let p = scanner.dataPlan, p.hasLimit {
                row(tr("Adatkeret"), String(format: "%.1f / %.0f GB", p.usedGB, p.limitGB))
            }
            if let last = scanner.lastScan { row(tr("Utolsó szkennelés"), Fmt.relative(last)) }

            if let r = updates.available {
                Button { updates.openDownload() } label: {
                    Label(tr("Új verzió: \(r.version) – letöltés"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }

            Divider()
            HStack {
                Button(tr("Megnyitás")) { MainWindow.show() }
                    .keyboardShortcut(.defaultAction)
                Button(scanner.isScanning ? tr("Szkennelés…") : tr("Szkennelés")) { Task { await scanner.scan() } }
                    .disabled(scanner.isScanning)
                Spacer()
                Button(tr("Kilépés")) { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { MainWindow.opener = { openWindow(id: "main") } }
    }

    private var routerLine: String {
        switch scanner.routerState {
        case .connected(_): return tr("Nincs mobiljel-adat")
        default: return tr("Mobiljelhez jelentkezz be a routerbe a főablakban.")
        }
    }

    private func signalLine(_ m: MobileInfo) -> String {
        let p = m.primary
        var parts: [String] = []
        if let r = p.rsrp { parts.append(String(format: "RSRP %.0f dBm", r)) }
        if let s = p.snr { parts.append(String(format: "SINR %.0f dB", s)) }
        if let b = p.band { parts.append(b) }
        return parts.joined(separator: " · ")
    }

    private func rate(_ arrow: String, _ v: Double, _ c: Color) -> some View {
        Text("\(arrow) \(Fmt.mbit(v))").font(.system(size: 20, weight: .light)).monospacedDigit().foregroundStyle(c)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Theme.dim)
            Spacer()
            Text(v).monospacedDigit()
        }
        .font(.system(size: 12))
    }
}

// MARK: - Beállítások kártya kiegészítése

struct ExtraSettings: View {
    @EnvironmentObject var updates: UpdateChecker
    @AppStorage(AppSettings.menuBarKey) private var menuBar = true
    @AppStorage(AppSettings.menuBarSpeedKey) private var menuBarSpeed = true
    @AppStorage(AppSettings.notifyNewKey) private var notifyNew = true
    @AppStorage(AppSettings.notifyChannelKey) private var notifyChannel = true
    @AppStorage(AppSettings.updateCheckKey) private var checkUpdates = true
    @State private var loginItem = LoginItem.isEnabled
    @State private var loginMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(tr("Ikon a menüsorban"), isOn: $menuBar)
            if menuBar {
                Toggle(tr("Letöltési sebesség az ikon mellett"), isOn: $menuBarSpeed).padding(.leading, 18)
            }
            Toggle(tr("Értesítés új eszközről"), isOn: $notifyNew)
                .onChange(of: notifyNew) { _, on in if on { Notifier.shared.requestPermission() } }
            Toggle(tr("Értesítés, ha a router magától csatornát vált (pl. radar)"), isOn: $notifyChannel)
                .onChange(of: notifyChannel) { _, on in if on { Notifier.shared.requestPermission() } }
            Toggle(tr("Indítás bejelentkezéskor"), isOn: Binding(get: { loginItem }, set: setLogin))
            if let m = loginMessage {
                Text(m).font(.system(size: 11)).foregroundStyle(Theme.dim)
                if LoginItem.status == .requiresApproval {
                    Button(tr("Bejelentkezési elemek megnyitása")) { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
            Toggle(tr("Frissítések automatikus keresése"), isOn: $checkUpdates)
            HStack {
                Button(updates.checking ? tr("Keresés…") : tr("Frissítés keresése most")) {
                    Task { await updates.check() }
                }
                .disabled(updates.checking)
                .controlSize(.small)
                if updates.available != nil {
                    Button(tr("Letöltés")) { updates.openDownload() }.controlSize(.small)
                }
            }
            if let m = updates.message {
                Text(m).font(.system(size: 11)).foregroundStyle(updates.available != nil ? Theme.green : Theme.dim)
            }
            Text(tr("Verzió: \(UpdateChecker.currentVersion)")).font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
        .toggleStyle(.checkbox)
        .font(.system(size: 12))
        .onAppear { loginItem = LoginItem.isEnabled }
    }

    private func setLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginMessage = LoginItem.status == .requiresApproval
                ? tr("Engedélyezd a Rendszerbeállítások › Általános › Bejelentkezési elemek alatt.") : nil
        } catch {
            loginMessage = tr("Nem sikerült: \(error.localizedDescription)")
        }
        loginItem = LoginItem.isEnabled || LoginItem.status == .requiresApproval
    }
}

/// Felső sáv a mellékpanelen, ha új verzió jelent meg.
struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateChecker

    var body: some View {
        if let r = updates.available {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.green)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("Új verzió: \(r.version)")).font(.system(size: 12.5, weight: .semibold))
                    Text(tr("Most: \(UpdateChecker.currentVersion)")).font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button(tr("Letöltés")) { updates.openDownload() }.controlSize(.small)
            }
            .padding(12)
            .background(Theme.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.green.opacity(0.35)))
        }
    }
}
