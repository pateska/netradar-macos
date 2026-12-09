import SwiftUI
import Charts

// MARK: - Oldalsáv kártya: internet állapot

struct ConnectivityCard: View {
    @EnvironmentObject var history: NetHistory
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Card(title: tr("INTERNET · FIGYELŐ")) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(statusColor).frame(width: 9, height: 9)
                Text(statusText).font(.system(size: 20, weight: .semibold)).foregroundStyle(statusColor)
                Spacer()
                if let ms = history.latency {
                    Text(tr("\(Int(ms.rounded())) ms")).font(.system(size: 15, weight: .medium)).monospacedDigit()
                        .foregroundStyle(ms < 60 ? Theme.green : ms < 150 ? Color.yellow : Theme.orange)
                }
            }
            if let o = history.openOutage {
                Text("\(o.label) · \(DurationFmt.short(o.duration))").font(.system(size: 11.5)).foregroundStyle(Theme.orange)
            }

            Chart {
                ForEach(Array(history.recent.enumerated()), id: \.offset) { _, p in
                    if let ms = p.ms {
                        BarMark(x: .value(tr("Idő"), p.t), y: .value(tr("ms"), min(ms, 200)), width: 2)
                            .foregroundStyle(Theme.cyan.opacity(0.75))
                    } else {
                        BarMark(x: .value(tr("Idő"), p.t), y: .value(tr("ms"), 200), width: 2)
                            .foregroundStyle(Color.red.opacity(0.8))
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartXScale(domain: Date().addingTimeInterval(-3600)...Date())
            .frame(height: 36)

            let s = history.summary(since: Date().addingTimeInterval(-86400))
            HStack {
                stat(tr("24 óra"), s.availability.map { String(format: "%.2f%%", $0 * 100) } ?? "–")
                Spacer()
                stat(tr("kiesés"), "\(s.outageCount)")
                Spacer()
                stat(tr("átlag"), s.avgLatency.map { tr("\(Int($0.rounded())) ms") } ?? "–")
            }
            Button(tr("Előzmények…")) { openWindow(id: "history") }.controlSize(.small)
        }
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            Text(k).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
        }
    }

    private var statusText: String {
        if history.openOutage != nil { return history.routerReachable ? tr("Nincs internet") : tr("Router nem elérhető") }
        if history.latency == nil { return history.recent.isEmpty ? tr("Mérés…") : tr("Ingadozik") }
        return tr("Online")
    }
    private var statusColor: Color {
        if history.openOutage != nil { return .red }
        if history.latency == nil { return history.recent.isEmpty ? Theme.dim : Theme.orange }
        return Theme.green
    }
}

// MARK: - Előzmények ablak

struct HistoryView: View {
    @EnvironmentObject var history: NetHistory
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.openWindow) private var openWindow
    @State private var range: Range = .day

    enum Range: String, CaseIterable, Identifiable {
        case hour = "1 óra", six = "6 óra", day = "24 óra", week = "7 nap"
        var id: String { rawValue }
        var seconds: TimeInterval {
            switch self { case .hour: 3600; case .six: 6 * 3600; case .day: 86400; case .week: 7 * 86400 }
        }
        /// Ennyi másodperces vödrökbe vonjuk össze a pontokat a grafikonhoz.
        var bucket: TimeInterval {
            switch self { case .hour: 0; case .six: 0; case .day: 300; case .week: 1800 }
        }
    }

    var body: some View {
        let since = Date().addingTimeInterval(-range.seconds)
        let s = history.summary(since: since)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: "chart.xyaxis.line").foregroundStyle(Theme.cyan)
                    Text(tr("Internet és 5G előzmények")).font(.system(size: 18, weight: .bold))
                    Spacer()
                    Picker("", selection: $range) {
                        ForEach(Range.allCases) { Text(trKey($0.rawValue)).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 300)
                    Button { openWindow(id: "vario") } label: { Label(tr("Helykereső"), systemImage: "dot.radiowaves.up.forward") }
                }

                HStack(spacing: 12) {
                    tile(tr("Elérhetőség"), s.availability.map { String(format: "%.2f%%", $0 * 100) } ?? "–",
                         s.outageTime > 0 ? tr("kiesve: \(DurationFmt.short(s.outageTime))") : tr("nem volt kiesés"))
                    tile(tr("Kiesések"), "\(s.outageCount)", tr("csak az internet oldali"))
                    tile(tr("Késés"), s.avgLatency.map { tr("\(Int($0.rounded())) ms") } ?? "–",
                         s.maxLatency.map { tr("csúcs: \(Int($0.rounded())) ms") } ?? "")
                    tile("5G RSRP", s.avgR5.map { String(format: "%.1f dBm", $0) } ?? "–", tr("átlag"))
                    tile("5G SINR", s.avgS5.map { String(format: "%.1f dB", $0) } ?? "–", tr("átlag"))
                    tile(tr("Cellaváltás"), "\(s.cellChanges)", "")
                }

                section(tr("Késés (ms) · piros: kiesés")) { latencyChart(since) }
                section(tr("Jelerősség – RSRP (dBm) · szaggatott: cellaváltás")) {
                    signalChart(since, k5: \.r5, k4: \.r4, unit: tr("dBm"))
                }
                section(tr("Jelminőség – SINR (dB)")) { signalChart(since, k5: \.s5, k4: \.s4, unit: tr("dB")) }

                HStack(alignment: .top, spacing: 14) {
                    section(tr("Kiesések")) { outageList(since) }
                    section(tr("Cellaváltások")) { cellList(since) }
                }

                Text(tr("A mérés akkor fut, amikor a NetRadar nyitva van. 5 másodpercenként pingeli az 1.1.1.1 és 8.8.8.8 címet, és a routert. Kiesés: legalább 10 mp-ig egyik sem válaszol. Ha a router sem, az helyi (WiFi) gond, nem a szolgáltatóé. Az adatok 30 napig maradnak meg."))
                    .font(.system(size: 11)).foregroundStyle(Theme.dim)
            }
            .padding(22)
        }
        .frame(minWidth: 940, minHeight: 700)
        .background(Theme.bg)
    }

    // MARK: Részek

    private func tile(_ k: String, _ v: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k).font(.system(size: 11)).foregroundStyle(Theme.dim)
            Text(v).font(.system(size: 19, weight: .semibold)).monospacedDigit()
            Text(sub).font(.system(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.cyan)
            c()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private struct LatPoint: Identifiable { let id: Int; let t: Date; let avg: Double?; let max: Double? }

    private func latencyPoints(_ since: Date) -> [LatPoint] {
        var src = history.pings.filter { $0.t >= since }.map { (t: $0.t, avg: $0.avg, max: $0.max) }
        if range == .hour || src.isEmpty {
            // rövid nézetben a friss 5 mp-es mérések is
            let lastStored = src.last?.t ?? since
            src += history.recent.filter { $0.t > lastStored.addingTimeInterval(60) }.map { (t: $0.t, avg: $0.ms, max: $0.ms) }
        }
        if range.bucket > 0 {
            let b = range.bucket
            let groups = Dictionary(grouping: src) { floor($0.t.timeIntervalSince1970 / b) }
            src = groups.keys.sorted().map { k in
                let g = groups[k]!
                let a = g.compactMap(\.avg)
                return (t: Date(timeIntervalSince1970: k * b), avg: a.isEmpty ? nil : a.reduce(0, +) / Double(a.count), max: g.compactMap(\.max).max())
            }
        }
        return src.enumerated().map { LatPoint(id: $0.offset, t: $0.element.t, avg: $0.element.avg, max: $0.element.max) }
    }

    private func latencyChart(_ since: Date) -> some View {
        let pts = latencyPoints(since)
        let outs = history.outages.filter { ($0.end ?? Date()) >= since }
        let top = min(max(pts.compactMap(\.max).max() ?? 50, 40), 400)
        return Chart {
            ForEach(outs) { o in
                RectangleMark(xStart: .value(tr("Kezdet"), max(o.start, since)), xEnd: .value(tr("Vége"), o.end ?? Date()),
                              yStart: .value("", 0), yEnd: .value("", top))
                    .foregroundStyle(Color.red.opacity(o.kind == .internet ? 0.35 : 0.18))
            }
            ForEach(pts) { p in
                if let m = p.max {
                    AreaMark(x: .value(tr("Idő"), p.t), yStart: .value(tr("átlag"), p.avg ?? m), yEnd: .value(tr("csúcs"), min(m, top)))
                        .foregroundStyle(Theme.cyan.opacity(0.15))
                }
                if let a = p.avg {
                    LineMark(x: .value(tr("Idő"), p.t), y: .value(tr("ms"), min(a, top)))
                        .foregroundStyle(Theme.cyan)
                    if pts.count < 40 {
                        PointMark(x: .value(tr("Idő"), p.t), y: .value(tr("ms"), min(a, top))).symbolSize(14).foregroundStyle(Theme.cyan)
                    }
                }
            }
        }
        .chartXScale(domain: since...Date())
        .chartYScale(domain: 0...top)
        .frame(height: 170)
        .overlay { if pts.isEmpty { empty } }
    }

    private struct SigPoint: Identifiable { let id: Int; let t: Date; let v: Double; let series: String }

    private func signalChart(_ since: Date, k5: KeyPath<SignalPoint, Double?>, k4: KeyPath<SignalPoint, Double?>, unit: String) -> some View {
        var src = history.signals.filter { $0.t >= since }
        if range.bucket > 0 {
            let b = range.bucket
            let groups = Dictionary(grouping: src) { floor($0.t.timeIntervalSince1970 / b) }
            src = groups.keys.sorted().map { k in
                let g = groups[k]!
                func m(_ kp: KeyPath<SignalPoint, Double?>) -> Double? {
                    let v = g.compactMap { $0[keyPath: kp] }
                    return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
                }
                return SignalPoint(t: Date(timeIntervalSince1970: k * b), r5: m(\.r5), s5: m(\.s5), q5: nil, r4: m(\.r4), s4: m(\.s4), q4: nil)
            }
        }
        var pts: [SigPoint] = []
        for (i, p) in src.enumerated() {
            if let v = p[keyPath: k5] { pts.append(SigPoint(id: i * 2, t: p.t, v: v, series: "5G")) }
            if let v = p[keyPath: k4] { pts.append(SigPoint(id: i * 2 + 1, t: p.t, v: v, series: "4G")) }
        }
        let cells = history.cellChanges.filter { $0.t >= since }
        return Chart {
            ForEach(cells) { c in
                RuleMark(x: .value(tr("Cellaváltás"), c.t))
                    .foregroundStyle(.white.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(pts) { p in
                LineMark(x: .value(tr("Idő"), p.t), y: .value(unit, p.v), series: .value(tr("Hálózat"), p.series))
                    .foregroundStyle(by: .value(tr("Hálózat"), p.series))
                if pts.count < 80 {
                    PointMark(x: .value(tr("Idő"), p.t), y: .value(unit, p.v))
                        .foregroundStyle(by: .value(tr("Hálózat"), p.series)).symbolSize(14)
                }
            }
        }
        .chartForegroundStyleScale(["5G": Theme.green, "4G": Theme.orange])
        .chartXScale(domain: since...Date())
        .chartYScale(domain: .automatic(includesZero: false))
        .frame(height: 170)
        .overlay { if pts.isEmpty { empty } }
    }

    private var empty: some View {
        Text(tr("Még nincs adat ebben az időszakban – a mérés most indult."))
            .font(.system(size: 12)).foregroundStyle(Theme.dim)
    }

    private func outageList(_ since: Date) -> some View {
        let os = history.outages.filter { ($0.end ?? Date()) >= since }.reversed()
        return VStack(alignment: .leading, spacing: 6) {
            if os.isEmpty { Text(tr("Nem volt kiesés.")).font(.system(size: 12)).foregroundStyle(Theme.dim) }
            ForEach(Array(os.prefix(30))) { o in
                HStack {
                    Circle().fill(o.kind == .internet ? Color.red : Theme.orange).frame(width: 7, height: 7)
                    Text(o.start.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                    Text(o.label).foregroundStyle(Theme.dim)
                    Spacer()
                    Text(o.end == nil ? tr("folyamatban · \(DurationFmt.short(o.duration))") : DurationFmt.short(o.duration)).monospacedDigit()
                }
                .font(.system(size: 12))
            }
        }
    }

    private func cellList(_ since: Date) -> some View {
        let cs = history.cellChanges.filter { $0.t >= since }.reversed()
        return VStack(alignment: .leading, spacing: 6) {
            if cs.isEmpty { Text(tr("Nem volt cellaváltás.")).font(.system(size: 12)).foregroundStyle(Theme.dim) }
            ForEach(Array(cs.prefix(30))) { c in
                HStack(alignment: .top) {
                    Text(c.t.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                    Text(c.text).foregroundStyle(Theme.dim)
                }
                .font(.system(size: 12))
            }
        }
    }
}
