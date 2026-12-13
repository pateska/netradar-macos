import Foundation
import Darwin

struct TrafficSample: Identifiable {
    let id = UUID()
    let time: Date
    let down: Double   // Mbit/s
    let up: Double
}

/// Ennek a Macnek az élő hálózati forgalma (az interfész bájtszámlálóiból).
@MainActor
final class TrafficMonitor: ObservableObject {
    @Published private(set) var down: Double = 0
    @Published private(set) var up: Double = 0
    @Published private(set) var history: [TrafficSample] = []
    @Published private(set) var sessionDown: UInt64 = 0
    @Published private(set) var sessionUp: UInt64 = 0

    var interface = "en0"
    private var last: (rx: UInt32, tx: UInt32, t: Date)?
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    private func sample() {
        guard let (rx, tx) = Self.counters(interface) else { return }
        let now = Date()
        defer { last = (rx, tx, now) }
        guard let l = last else { return }
        let dt = now.timeIntervalSince(l.t)
        guard dt > 0 else { return }
        let drx = UInt64(rx &- l.rx), dtx = UInt64(tx &- l.tx)   // 32 bites átfordulás kezelése
        sessionDown += drx
        sessionUp += dtx
        down = Double(drx) * 8 / dt / 1_000_000
        up = Double(dtx) * 8 / dt / 1_000_000
        history.append(TrafficSample(time: now, down: down, up: up))
        if history.count > 90 { history.removeFirst(history.count - 90) }
    }

    static func counters(_ name: String) -> (UInt32, UInt32)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, Int32(sa.pointee.sa_family) == AF_LINK,
                  String(cString: ifa.ifa_name) == name, let data = ifa.ifa_data else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            return (d.ifi_ibytes, d.ifi_obytes)
        }
        return nil
    }
}

enum Fmt {
    /// Kapcsolati sebesség bit/s-ból: "1 Gbit/s", "2.5 Gbit/s", "100 Mbit/s", "866 Mbit/s".
    static func linkSpeed(_ bps: Double) -> String {
        let m = bps / 1_000_000
        if m >= 1000 {
            let g = m / 1000
            return (g == g.rounded() ? String(format: "%.0f", g) : String(format: "%.1f", g)) + " Gbit/s"
        }
        return String(format: "%.0f", m) + " Mbit/s"
    }

    static func mbit(_ v: Double) -> String {
        v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)
    }

    static func bytes(_ b: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)
    }

    static func ms(_ v: Double?) -> String {
        guard let v else { return "–" }
        return v < 1 ? tr("<1 ms") : String(format: "%.0f ms", v)
    }

    static func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: AppLanguage.current == .en ? "en_US" : "hu_HU")
        f.unitsStyle = .short
        return Date().timeIntervalSince(d) < 30 ? tr("most") : f.localizedString(for: d, relativeTo: Date())
    }

    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: AppLanguage.current == .en ? "en_US" : "hu_HU")
        f.dateFormat = AppLanguage.current == .en ? "MMM d, yyyy HH:mm" : "yyyy. MM. dd. HH:mm"
        return f.string(from: d)
    }
}
