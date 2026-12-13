import SwiftUI

// MARK: - A router magától történő csatornaváltásai (pl. radar miatt a DFS csatornákon)
//
// A WiFi adatokat a ScanEngine percenként frissíti; itt figyeljük, változott-e egy sáv csatornája.
// Ha a változást nem a NetRadar kérte, naplózzuk és (ha be van kapcsolva) értesítünk.
// DFS csatornáról való elváltásnál valószínűleg radart érzékelt a router.

struct ChannelEvent: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var band: String          // ConnectionType nyers értéke
    var ssid: String
    var from: Int
    var to: Int
    var likelyRadar: Bool

    var connection: ConnectionType? { ConnectionType(rawValue: band) }
}

@MainActor
final class ChannelWatch: ObservableObject {
    static let shared = ChannelWatch()

    @Published private(set) var events: [ChannelEvent] = []
    /// Mióta figyeljük (az első megfigyelés ideje).
    @Published private(set) var since: Date?

    private var last: [String: Int]                 // ifname → utoljára látott csatorna
    private var expectedUntil: [String: Date] = [:] // a NetRadarból kért váltás ideje alatt nem jelzünk

    private static let lastKey = "channelWatch.last"
    private static let sinceKey = "channelWatch.since"

    private static var file: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetRadar", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("channel-events.json")
    }

    private init() {
        last = UserDefaults.standard.dictionary(forKey: Self.lastKey) as? [String: Int] ?? [:]
        since = UserDefaults.standard.object(forKey: Self.sinceKey) as? Date
        if let data = try? Data(contentsOf: Self.file) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            events = (try? dec.decode([ChannelEvent].self, from: data)) ?? []
        }
    }

    /// A NetRadar WiFi szerkesztője hívja mentés előtt: az ezutáni váltás szándékos.
    func expectChange(_ ifnames: [String]) {
        for i in ifnames { expectedUntil[i] = Date().addingTimeInterval(15 * 60) }
    }

    func observe(_ nets: [WifiNetwork]) {
        if since == nil {
            since = Date()
            UserDefaults.standard.set(since, forKey: Self.sinceKey)
        }
        var changed = false
        for w in nets where w.enabled && w.connection != .guest {
            guard let ch = w.channel, ch > 0 else { continue }     // CAC alatt a router 0-t vagy semmit sem ad
            let prev = last[w.ifname]
            if prev != ch { last[w.ifname] = ch; changed = true }
            guard let prev, prev != ch else { continue }
            if let until = expectedUntil[w.ifname], until > Date() { continue }

            let radar = w.connection == .ghz5 && WifiMath.isDFS(prev)
            let e = ChannelEvent(date: Date(), band: w.connection.rawValue, ssid: w.ssid, from: prev, to: ch, likelyRadar: radar)
            events.insert(e, at: 0)
            notify(e)
        }
        if changed { UserDefaults.standard.set(last, forKey: Self.lastKey) }
        prune()
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-90 * 86400)
        let kept = Array(events.filter { $0.date > cutoff }.prefix(200))
        if kept.count != events.count { events = kept }
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(events).write(to: Self.file, options: .atomic)
    }

    private func notify(_ e: ChannelEvent) {
        guard AppSettings.notifyChannelChange else { return }
        let band = e.connection?.label ?? e.band
        Notifier.shared.post(
            id: "channel-\(e.id)",
            title: e.likelyRadar ? tr("Radar miatti csatornaváltás (\(band))") : tr("A router csatornát váltott (\(band))"),
            body: e.likelyRadar
                ? tr("Ch \(e.from) → Ch \(e.to). A router valószínűleg radart érzékelt a DFS csatornán; az 5 GHz-es eszközök rövid időre lecsatlakozhattak.")
                : tr("Ch \(e.from) → Ch \(e.to), nem a NetRadarból (automatikus csatornaválasztás vagy a router felülete)."))
    }
}

/// Lista a csatornaváltásokról (a szomszédos WiFi ablak alján).
struct ChannelEventsView: View {
    @ObservedObject var watch = ChannelWatch.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("CSATORNAVÁLTÁSOK")).font(.system(size: 11, weight: .bold)).tracking(1).foregroundStyle(Theme.cyan)
            if watch.events.isEmpty {
                Text(watch.since.map { tr("A router \($0.formatted(date: .abbreviated, time: .omitted)) óta nem váltott magától csatornát.") }
                     ?? tr("Még nincs adat: a figyelés a router bejelentkezés után indul."))
                    .font(.system(size: 11)).foregroundStyle(Theme.dim)
            } else {
                let radar = watch.events.filter(\.likelyRadar).count
                if radar > 0 {
                    Text(tr("\(radar) radar miatti váltás az elmúlt 90 napban"))
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.orange)
                }
                ForEach(watch.events.prefix(12)) { e in
                    HStack(spacing: 8) {
                        Image(systemName: e.likelyRadar ? "dot.radiowaves.left.and.right" : "arrow.left.arrow.right")
                            .foregroundStyle(e.likelyRadar ? Theme.orange : Theme.dim).frame(width: 16)
                        Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).monospacedDigit()
                        Text(e.connection?.label ?? e.band).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(e.connection?.color ?? Theme.dim)
                        Text("Ch \(e.from) → Ch \(e.to)").font(.system(size: 11)).monospacedDigit()
                        Spacer()
                        Text(e.likelyRadar ? tr("radar (DFS)") : tr("magától")).font(.system(size: 10.5))
                            .foregroundStyle(e.likelyRadar ? Theme.orange : Theme.dim)
                    }
                }
            }
        }
    }
}
