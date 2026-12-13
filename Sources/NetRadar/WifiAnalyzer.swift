import SwiftUI
import CoreWLAN
import CoreLocation

// MARK: - Szomszédos WiFi-k és csatornaajánlás
//
// A Mac saját WiFi kártyájával néz körül (CoreWLAN), a routert nem kérdezi és nem állítja.
// A csatornaváltás a meglévő WiFi szerkesztőn át történik, a szokásos megerősítéssel.

struct NeighborNet: Identifiable, Hashable {
    let id = UUID()
    var ssid: String?
    var channel: Int
    var band: ConnectionType      // .ghz24 / .ghz5 / .ghz6
    var width: Int                // MHz
    var rssi: Int                 // dBm
    var isOwn: Bool
}

struct ChannelScore: Identifiable, Hashable {
    var channel: Int
    var level: Double             // a csatornán érezhető zavar, dBm (−100 = tiszta)
    var dfs: Bool
    var id: Int { channel }
}

struct BandAdvice: Identifiable {
    var network: WifiNetwork
    var width: Int
    var current: Int?
    var scores: [ChannelScore]
    var best: ChannelScore?
    var currentScore: ChannelScore?
    var shouldChange: Bool
    var id: String { network.id }
    var band: ConnectionType { network.connection }
}

enum WifiMath {
    static func mw(_ dbm: Double) -> Double { pow(10, dbm / 10) }
    static func dbm(_ mw: Double) -> Double { 10 * log10(max(mw, 1e-12)) }

    static func isDFS(_ ch: Int) -> Bool { (52...144).contains(ch) }
    /// Az időjárási radarok sávja (5600–5650 MHz): itt 10 perces csatornafigyelés (CAC) kötelező.
    static func isWeatherRadar(_ ch: Int) -> Bool { (120...128).contains(ch) }

    /// Az 5 GHz-es blokk 20 MHz-es csatornái, amit egy adott elsődleges csatorna és szélesség lefed.
    static func subchannels(_ ch: Int, width: Int) -> [Int] {
        let n = max(1, width / 20)
        let start: Int
        switch ch {
        case ..<100: start = 36
        case 100..<149: start = 100
        default: start = 149
        }
        let idx = max(0, (ch - start) / 4)
        let first = start + (idx / n) * n * 4
        return (0..<n).map { first + $0 * 4 }
    }

    /// Mekkora részben zavarja egy szomszéd a jelölt csatornát (0…1).
    static func overlap(candidate c: Int, width: Int, band: ConnectionType, neighbor n: NeighborNet) -> Double {
        if band == .ghz24 {
            // 5 MHz-es lépésköz, ~22 MHz széles csatornák: 4-nél közelebbi csatornák fedik egymást.
            // A részleges átfedés rosszabb, mint az azonos csatorna (ott legalább kivárják egymást).
            var d = abs(c - n.channel)
            if n.width >= 40 || width >= 40 { d = max(0, d - 2) }
            switch d {
            case 0: return 0.7
            case 1: return 0.9
            case 2: return 0.7
            case 3: return 0.45
            case 4: return 0.2
            default: return 0
            }
        }
        let mine = Set(subchannels(c, width: width))
        let theirs = subchannels(n.channel, width: n.width)
        let shared = theirs.filter { mine.contains($0) }.count
        guard shared > 0 else { return 0 }
        var f = Double(shared) / Double(theirs.count)
        if n.channel == c { f = 1 }                    // azonos elsődleges csatorna: közvetlen verseny
        return f
    }

    static func level(candidate c: Int, width: Int, band: ConnectionType, neighbors: [NeighborNet]) -> Double {
        var total = mw(-100)                           // zajszint
        for n in neighbors where !n.isOwn && n.band == band {
            total += mw(Double(n.rssi)) * overlap(candidate: c, width: width, band: band, neighbor: n)
        }
        return dbm(total)
    }

    /// Mennyire „drága” egy csatorna az ajánláshoz: a zavarhoz hozzáadunk egy kis büntetést
    /// a nem szabványos 2,4 GHz-es csatornákra és a radar miatt váltani kényszerülő DFS csatornákra.
    static func cost(_ s: ChannelScore, band: ConnectionType) -> Double {
        var c = s.level
        if band == .ghz24 && ![1, 6, 11, 13].contains(s.channel) { c += 2 }
        if s.dfs { c += 3 }
        return c
    }

    static func levelText(_ dbm: Double) -> String {
        switch dbm {
        case ..<(-85): return tr("tiszta")
        case ..<(-72): return tr("enyhe zavar")
        case ..<(-62): return tr("közepes zavar")
        default: return tr("erős zavar")
        }
    }

    static func levelColor(_ dbm: Double) -> Color {
        switch dbm {
        case ..<(-80): return Theme.green
        case ..<(-65): return Theme.orange
        default: return Color(red: 1, green: 0.35, blue: 0.35)
        }
    }
}

/// Helyhozzáférés: a macOS csak ezzel adja ki a szomszédos hálózatok nevét.
@MainActor
final class LocationGate: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationGate()
    private let manager = CLLocationManager()
    @Published var status: CLAuthorizationStatus

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    var granted: Bool { !(status == .notDetermined || status == .denied || status == .restricted) }
    var undecided: Bool { status == .notDetermined }

    func request() { manager.requestWhenInUseAuthorization() }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in self.status = s }
    }
}

@MainActor
final class WifiAnalyzer: ObservableObject {
    static let shared = WifiAnalyzer()

    @Published var neighbors: [NeighborNet] = []
    @Published var advice: [BandAdvice] = []
    @Published var scanning = false
    @Published var lastScan: Date?
    @Published var error: String?
    @Published var namesHidden = false

    var hasBetterChannel: Bool { advice.contains { $0.shouldChange } }

    private struct Raw: Sendable { var ssid: String?; var channel: Int; var band: Int; var width: Int; var rssi: Int }

    /// Körülnéz a Mac WiFi kártyájával (néhány másodperc), és kiszámolja az ajánlást.
    func scan(wifi: [WifiNetwork]) async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        error = nil
        let result: Result<[Raw], Error> = await Task.detached(priority: .userInitiated) {
            guard let iface = CWWiFiClient.shared().interface() else {
                return .failure(NSError(domain: "NetRadar", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: tr("Ezen a Macen nincs WiFi kártya.")]))
            }
            guard iface.powerOn() else {
                return .failure(NSError(domain: "NetRadar", code: 2,
                                        userInfo: [NSLocalizedDescriptionKey: tr("A Mac WiFi-je ki van kapcsolva, kapcsold be a kereséshez (csatlakozni nem kell).")]))
            }
            do {
                let nets = try iface.scanForNetworks(withSSID: nil)
                return .success(nets.compactMap { n in
                    guard let ch = n.wlanChannel else { return nil }
                    let width: Int
                    switch ch.channelWidth {
                    case .width40MHz: width = 40
                    case .width80MHz: width = 80
                    case .width160MHz: width = 160
                    default: width = 20
                    }
                    return Raw(ssid: n.ssid, channel: ch.channelNumber, band: ch.channelBand.rawValue, width: width, rssi: n.rssiValue)
                })
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .failure(let e):
            self.error = e.localizedDescription
        case .success(let raw):
            apply(raw, wifi: wifi)
            lastScan = Date()
        }
    }

    private func apply(_ raw: [Raw], wifi: [WifiNetwork]) {
        let own = Set(wifi.map(\.ssid).filter { !$0.isEmpty })
        namesHidden = !raw.isEmpty && raw.allSatisfy { $0.ssid == nil }
        var list: [NeighborNet] = raw.compactMap { r in
            let band: ConnectionType
            switch r.band {
            case CWChannelBand.band2GHz.rawValue: band = .ghz24
            case CWChannelBand.band5GHz.rawValue: band = .ghz5
            case CWChannelBand.band6GHz.rawValue: band = .ghz6
            default: return nil
            }
            return NeighborNet(ssid: r.ssid, channel: r.channel, band: band, width: r.width, rssi: r.rssi,
                               isOwn: r.ssid.map { own.contains($0) } ?? false)
        }
        // Név nélkül (nincs helyhozzáférés) a saját hálózatot csak becsülni tudjuk:
        // sávonként a router csatornáján lévő legerősebb jel.
        if namesHidden {
            for w in wifi where w.enabled {
                guard let ch = w.channel,
                      let i = list.indices.filter({ list[$0].band == w.connection && list[$0].channel == ch })
                        .max(by: { list[$0].rssi < list[$1].rssi }) else { continue }
                list[i].isOwn = true
            }
        }
        neighbors = list.sorted { $0.rssi > $1.rssi }
        advice = wifi.filter { $0.enabled && ($0.connection == .ghz24 || $0.connection == .ghz5) }
            .sorted { $0.connection.order < $1.connection.order }
            .map { advise($0, neighbors: list) }
    }

    private func advise(_ w: WifiNetwork, neighbors: [NeighborNet]) -> BandAdvice {
        let band = w.connection
        let width = Int(w.bandwidth ?? "") ?? (band == .ghz24 ? 20 : 80)
        var candidates = w.channels.filter { $0.channel != 0 && (w.bandwidth == nil || $0.widths.contains(w.bandwidth!)) }
            .map(\.channel)
        if candidates.isEmpty {
            candidates = band == .ghz24 ? Array(1...13) : [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140]
        }
        let scores = candidates.sorted().map {
            ChannelScore(channel: $0, level: WifiMath.level(candidate: $0, width: width, band: band, neighbors: neighbors),
                         dfs: band == .ghz5 && WifiMath.isDFS($0))
        }
        let best = scores.min { WifiMath.cost($0, band: band) < WifiMath.cost($1, band: band) }
        let current = w.channel
        let cur = current.map { c in
            scores.first { $0.channel == c }
                ?? ChannelScore(channel: c, level: WifiMath.level(candidate: c, width: width, band: band, neighbors: neighbors),
                                dfs: band == .ghz5 && WifiMath.isDFS(c))
        }
        var change = false
        if let best, let cur, best.channel != cur.channel {
            // csak akkor javasoljuk, ha érezhetően jobb (legalább 6 dB, azaz negyed akkora zavar)
            change = WifiMath.cost(best, band: band) <= WifiMath.cost(cur, band: band) - 6 && cur.level > -85
        }
        return BandAdvice(network: w, width: width, current: current, scores: scores, best: best,
                          currentScore: cur, shouldChange: change)
    }

    /// Ritka háttérfrissítés az ajánlás jelzéséhez: csak ha a Mac nem WiFi-n internetezik,
    /// hogy a keresés ne okozzon akadást.
    private var backgroundStarted = false
    func startBackground(scanner: ScanEngine) {
        guard !backgroundStarted else { return }
        backgroundStarted = true
        Task { @MainActor [weak scanner] in
            try? await Task.sleep(for: .seconds(60))
            while let s = scanner {
                if !s.wifi.isEmpty, let me = s.info, ConnectionType.currentMac(interface: me.name) == .wired {
                    await scan(wifi: s.wifi)
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }
}

// MARK: - Nézetek

/// Sor a WiFi kártyán: megnyitja az elemzőt, és jelez, ha van jobb csatorna.
struct WifiAnalyzerRow: View {
    @ObservedObject var analyzer = WifiAnalyzer.shared
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(Theme.cyan)
                Text(tr("Szomszédos WiFi-k")).font(.system(size: 12)).lineLimit(1)
                Spacer()
                if analyzer.hasBetterChannel {
                    Text(tr("jobb csatorna")).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.orange)
                        .lineLimit(1).fixedSize()
                } else if let n = analyzer.lastScan.map({ _ in analyzer.neighbors.filter { !$0.isOwn }.count }) {
                    Text(tr("\(n) szomszéd")).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.dim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct WifiAnalyzerSheet: View {
    @EnvironmentObject var scanner: ScanEngine
    @ObservedObject var analyzer = WifiAnalyzer.shared
    @ObservedObject var location = LocationGate.shared
    @Environment(\.dismiss) private var dismiss
    @State private var applying: ApplyTarget?

    struct ApplyTarget: Identifiable { var network: WifiNetwork; var channel: Int; var id: String { network.id + "\(channel)" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(tr("Szomszédos WiFi-k és csatornák"), systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.cyan)
                Spacer()
                if analyzer.scanning { ProgressView().controlSize(.small) }
                Button(tr("Újrakeresés")) { Task { await analyzer.scan(wifi: scanner.wifi) } }
                    .disabled(analyzer.scanning || scanner.wifi.isEmpty)
                Button(tr("Kész")) { dismiss() }.keyboardShortcut(.defaultAction)
            }

            if scanner.wifi.isEmpty {
                note(tr("Jelentkezz be a routerbe, hogy tudjam, melyik csatornán vannak a saját hálózataid."), icon: "lock")
            }
            if let e = analyzer.error { note(e, icon: "exclamationmark.triangle", color: Theme.orange) }
            if location.undecided || (analyzer.namesHidden && !location.granted) {
                HStack(spacing: 8) {
                    Image(systemName: "location").foregroundStyle(Theme.orange)
                    Text(tr("A macOS csak helyhozzáféréssel mutatja a hálózatok nevét. Nélküle is működik, de a saját hálózatot csak becsülni tudom."))
                        .font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if location.undecided {
                        Button(tr("Engedélyezés…")) { location.request() }.controlSize(.small)
                    } else {
                        Button(tr("Beállítások…")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                        }.controlSize(.small)
                    }
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(analyzer.advice) { a in bandCard(a) }
                    ChannelEventsView()
                    if !analyzer.neighbors.isEmpty { neighborList }
                    Text(tr("A keresés a Mac helyéről történik: a router mellett más lehet a kép. A váltás után a WiFi eszközök pár másodpercre lecsatlakoznak."))
                        .font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                }
            }
            if let t = analyzer.lastScan {
                Text(tr("Utolsó keresés: \(t.formatted(date: .omitted, time: .shortened))")).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
            }
        }
        .padding(20)
        .frame(width: 560, height: 680)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .task {
            if location.undecided { location.request() }
            if analyzer.lastScan == nil || Date().timeIntervalSince(analyzer.lastScan!) > 120 {
                await analyzer.scan(wifi: scanner.wifi)
            }
            // fejlesztői mód (README-képek): a lap a menüből nem menthető, ezért itt mentjük
            if WindowSnapshot.enabled {
                try? await Task.sleep(for: .seconds(1))
                WindowSnapshot.saveAll()
            }
        }
        .onChange(of: location.granted) { _, ok in
            if ok { Task { await analyzer.scan(wifi: scanner.wifi) } }
        }
        .sheet(item: $applying) { t in
            WifiEditSheet(network: t.network, presetChannel: t.channel).environmentObject(scanner)
        }
    }

    private func note(_ text: String, icon: String, color: Color = Theme.dim) -> some View {
        Label(text, systemImage: icon).font(.system(size: 11.5)).foregroundStyle(color)
    }

    private func bandCard(_ a: BandAdvice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(a.band.label).font(.system(size: 12, weight: .bold)).foregroundStyle(a.band.color)
                Text(a.network.ssid).font(.system(size: 12)).lineLimit(1)
                Spacer()
                Text(tr("\(a.width) MHz")).font(.system(size: 11)).foregroundStyle(Theme.dim)
            }
            if let cur = a.currentScore {
                HStack(spacing: 6) {
                    Text(tr("Most: Ch \(cur.channel)\(a.network.autoChannel ? " (auto)" : "")")).font(.system(size: 12, weight: .semibold))
                    Text("· " + WifiMath.levelText(cur.level)).font(.system(size: 12)).foregroundStyle(WifiMath.levelColor(cur.level))
                    Text(String(format: "(%.0f dBm)", cur.level)).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                }
            }
            chart(a)
            if a.shouldChange, let best = a.best {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill").foregroundStyle(Theme.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Javaslat: Ch \(best.channel)")).font(.system(size: 12.5, weight: .bold))
                        Text(reason(a, best)).font(.system(size: 11)).foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(tr("Ch \(best.channel) beállítása…")) { applying = ApplyTarget(network: a.network, channel: best.channel) }
                        .controlSize(.small)
                }
                .padding(10)
                .background(Theme.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            } else if a.currentScore != nil {
                Label(tr("A jelenlegi csatorna jó, nem érdemes váltani."), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.green)
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.stroke))
    }

    private func reason(_ a: BandAdvice, _ best: ChannelScore) -> String {
        var t = tr("\(WifiMath.levelText(best.level).capitalized) (\(Int(best.level.rounded())) dBm) a mostani \(Int((a.currentScore?.level ?? 0).rounded())) dBm helyett.")
        if best.dfs {
            let block = WifiMath.subchannels(best.channel, width: a.width)
            if block.contains(where: WifiMath.isWeatherRadar) {
                t += " " + tr("DFS csatorna az időjárási radar sávjában (120–128): a váltás után akár 10 percig nincs 5 GHz-es WiFi, és ha a router radart érzékel, magától átvált.")
            } else {
                t += " " + tr("DFS csatorna: a váltás után kb. 1 percig nincs 5 GHz-es WiFi, és ha a router radart érzékel, magától átvált.")
            }
        }
        if a.band == .ghz24 && best.channel >= 12 {
            t += " " + tr("Néhány (főleg amerikai) eszköz nem látja a 12–13-as csatornát: ha valami nem csatlakozik vissza, válts vissza.")
        }
        return t
    }

    private func chart(_ a: BandAdvice) -> some View {
        let maxH: CGFloat = 54
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: a.scores.count > 14 ? 3 : 6) {
                ForEach(a.scores) { s in
                    let h = max(3, min(1, (s.level + 100) / 60) * maxH)
                    let isCur = s.channel == a.current
                    let isBest = a.shouldChange && s.channel == a.best?.channel
                    VStack(spacing: 3) {
                        if isBest { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(Theme.orange) }
                        RoundedRectangle(cornerRadius: 3)
                            .fill(WifiMath.levelColor(s.level).opacity(isCur || isBest ? 0.95 : 0.55))
                            .frame(width: 18, height: h)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(isCur ? Color.white : .clear, lineWidth: 1.5))
                        Text("\(s.channel)").font(.system(size: 9, weight: isCur ? .bold : .regular)).monospacedDigit()
                            .foregroundStyle(isCur ? .white : Theme.dim)
                    }
                    .frame(height: maxH + 26, alignment: .bottom)
                    .help(tr("Ch \(s.channel): \(WifiMath.levelText(s.level)) (\(Int(s.level.rounded())) dBm)\(s.dfs ? " · DFS" : "")"))
                }
            }
        }
    }

    private var neighborList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("LÁTHATÓ HÁLÓZATOK")).font(.system(size: 11, weight: .bold)).tracking(1).foregroundStyle(Theme.cyan)
            ForEach(analyzer.neighbors) { n in
                HStack(spacing: 8) {
                    Image(systemName: "wifi").foregroundStyle(n.band.color).frame(width: 16)
                    Text(n.ssid.map { $0.isEmpty ? tr("(rejtett)") : $0 } ?? tr("(név nem látható)"))
                        .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                    if n.isOwn {
                        Text(tr("saját")).font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.green)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Theme.green.opacity(0.15), in: Capsule())
                    }
                    Spacer()
                    Text("\(n.band.label) · Ch \(n.channel) · \(n.width) MHz").font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                    Text("\(n.rssi) dBm").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(WifiMath.levelColor(Double(n.rssi))).frame(width: 58, alignment: .trailing)
                }
                .opacity(n.isOwn ? 0.65 : 1)
            }
        }
    }
}
