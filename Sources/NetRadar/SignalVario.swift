import SwiftUI
import Charts
import AVFoundation

// MARK: - Helykereső („vario”)
//
// Másodpercenként lekéri a router 5G-jelét, és hanggal jelzi, jobb vagy rosszabb-e a hely,
// mint a siklóernyős variométer: javulásnál egyre magasabb és sűrűbb csipogás,
// romlásnál mély, búgó hang, közel azonos jelnél csend.

// MARK: Hanggenerátor

final class VarioTone {
    enum Mode { case silent, beep(freq: Double, rate: Double), sink(freq: Double) }

    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private let lock = NSLock()
    private var sampleRate = 48_000.0

    // a hangszál olvassa (zárral védve)
    private var mode: Mode = .silent
    private var chirpLeft = 0
    private var chirpLen = 1

    // csak a hangszál használja
    private var phase = 0.0, gatePhase = 0.0, amp = 0.0, curFreq = 600.0

    var volume: Float = 0.6 { didSet { engine.mainMixerNode.outputVolume = volume } }

    init() {
        sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        if sampleRate <= 0 { sampleRate = 48_000 }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        let sr = sampleRate
        let n = AVAudioSourceNode(format: fmt) { [unowned self] _, _, frameCount, abl -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(abl)
            self.lock.lock()
            let m = self.mode
            var chirp = self.chirpLeft
            let chirpLen = self.chirpLen
            self.chirpLeft = max(0, self.chirpLeft - Int(frameCount))
            self.lock.unlock()

            for i in 0..<Int(frameCount) {
                var gate = 0.0
                var target = self.curFreq
                switch m {
                case .silent:
                    gate = 0
                case let .beep(f, rate):
                    target = f
                    self.gatePhase += rate / sr
                    if self.gatePhase >= 1 { self.gatePhase -= 1 }
                    gate = self.gatePhase < 0.42 ? 1 : 0
                case let .sink(f):
                    target = f
                    self.gatePhase += 1.2 / sr
                    if self.gatePhase >= 1 { self.gatePhase -= 1 }
                    gate = 0.55 + 0.35 * sin(2 * .pi * self.gatePhase)
                }
                if chirp > 0 {
                    // új rekord: két gyors, magas hang
                    let pos = chirpLen - chirp
                    gate = (pos % (chirpLen / 2)) < chirpLen / 3 ? 1 : 0
                    target = pos < chirpLen / 2 ? 1500 : 2000
                    chirp -= 1
                }
                self.curFreq += (target - self.curFreq) * (chirp > 0 ? 0.05 : 0.002)
                self.amp += (gate - self.amp) * 0.004
                self.phase += self.curFreq / sr
                if self.phase >= 1 { self.phase -= 1 }
                let s = Float(sin(2 * .pi * self.phase) * self.amp * 0.32)
                for b in bufs { b.mData?.assumingMemoryBound(to: Float.self)[i] = s }
            }
            return noErr
        }
        node = n
        engine.attach(n)
        engine.connect(n, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = volume
    }

    func start() { if !engine.isRunning { try? engine.start() } }
    func stop() { set(.silent); engine.stop() }

    func set(_ m: Mode) { lock.lock(); mode = m; lock.unlock() }

    func chirp() {
        lock.lock()
        chirpLen = Int(sampleRate * 0.26)
        chirpLeft = chirpLen
        lock.unlock()
    }
}

// MARK: Logika

@MainActor
final class SignalVario: ObservableObject {
    enum Metric: String, CaseIterable, Identifiable {
        case combined = "Kombinált", rsrp = "Jelerősség (RSRP)", sinr = "Jelminőség (SINR)"
        var id: String { rawValue }
        var unit: String { self == .combined ? tr("pont") : tr("dB") + (self == .rsrp ? "m" : "") }
        /// Ennyi egység eltérés alatt csend van (holtsáv).
        var deadband: Double { self == .rsrp ? 1.5 : 1.0 }
        /// Ennyi egységnél éri el a hang a legmagasabb/legmélyebb szintet.
        var fullScale: Double { self == .combined ? 15 : (self == .rsrp ? 12 : 8) }
    }
    enum Mode: String, CaseIterable, Identifiable {
        case baseline = "Kiinduló helyhez képest", trend = "Változás (vario)"
        var id: String { rawValue }
    }

    @Published var metric: Metric = .combined { didSet { if oldValue != metric { resetReference() } } }
    @Published var mode: Mode = .baseline
    @Published var soundOn = true { didSet { if !soundOn { tone.set(.silent) } } }
    @Published var volume: Double = 0.6 { didSet { tone.volume = Float(volume) } }

    @Published private(set) var running = false
    @Published private(set) var info: MobileInfo?
    @Published private(set) var score: Double?
    @Published private(set) var smooth: Double?
    @Published private(set) var baseline: Double?
    @Published private(set) var best: (value: Double, at: Date)?
    @Published private(set) var history: [(t: Date, v: Double)] = []
    @Published private(set) var diff: Double = 0
    @Published private(set) var updateEvery: Double?
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var noData = false
    @Published private(set) var usingLTE = false

    private let tone = VarioTone()
    private var slow: Double?
    private var lastRaw: [Double?] = []
    private var changeTimes: [Date] = []
    private var baselineSamples: [Double] = []

    private weak var scanner: ScanEngine?
    private var workers: [Task<Void, Never>] = []
    private var lastApplied = Date.distantPast

    /// A router egy jel-lekérdezésre 3–6 mp-et vár. Két, eltolva induló lekérdezési szál fut,
    /// így nagyjából kétszer olyan sűrűn jön új mérés; a régebben indított, később érkező választ eldobjuk.
    func start(_ scanner: ScanEngine) {
        guard !running else { return }
        running = true
        self.scanner = scanner
        scanner.varioActive = true
        tone.start()
        workers = (0..<2).map { i in
            Task { [weak self] in
                if i > 0 { try? await Task.sleep(for: .milliseconds(2200)) }
                while !Task.isCancelled {
                    let asked = Date()
                    let m = await scanner.fetchMobileNow()
                    guard let self, !Task.isCancelled else { return }
                    if asked > self.lastApplied || m == nil {
                        if m != nil { self.lastApplied = asked }
                        self.ingest(m)
                    }
                    try? await Task.sleep(for: .milliseconds(m == nil ? 2000 : 300))
                }
            }
        }
    }

    func stop() {
        workers.forEach { $0.cancel() }
        workers = []
        running = false
        scanner?.varioActive = false
        tone.stop()
    }

    func setBaselineHere() {
        baseline = smooth ?? score
        baselineSamples = []
        best = nil
        updateTone()
    }

    func resetBest() { best = nil }

    private func resetReference() {
        baseline = nil; baselineSamples = []; best = nil; slow = nil; smooth = nil; history = []
        if let info { ingest(info, force: true) }
    }

    static func value(_ m: MobileInfo, _ metric: Metric) -> (Double?, lte: Bool) {
        let c = m.nr.rsrp != nil ? m.nr : m.lte
        let lte = m.nr.rsrp == nil
        switch metric {
        case .rsrp: return (c.rsrp, lte)
        case .sinr: return (c.snr, lte)
        case .combined:
            guard let r = c.rsrp else { return (nil, lte) }
            let rn = min(max((r + 120) / 50, 0), 1)                   // -120 … -70 dBm
            let sn = c.snr.map { min(max(($0 + 5) / 30, 0), 1) } ?? rn // -5 … 25 dB
            return (((rn * 0.5 + sn * 0.5) * 100 * 10).rounded() / 10, lte)
        }
    }

    private func ingest(_ m: MobileInfo?, force: Bool = false) {
        guard let m else {
            noData = true
            tone.set(.silent)
            return
        }
        noData = false
        info = m
        let (v, lte) = Self.value(m, metric)
        usingLTE = lte
        guard let v else { noData = true; tone.set(.silent); return }

        // a router csak néhány másodpercenként frissíti a mért értéket: csak valódi változásnál lépünk
        let raw: [Double?] = [m.nr.rsrp, m.nr.snr, m.nr.rsrq, m.lte.rsrp, m.lte.snr]
        let changed = raw != lastRaw || force
        lastRaw = raw
        let now = Date()
        if changed {
            changeTimes.append(now)
            changeTimes = Array(changeTimes.suffix(8))
            if changeTimes.count >= 3 {
                updateEvery = changeTimes.last!.timeIntervalSince(changeTimes.first!) / Double(changeTimes.count - 1)
            }
            lastUpdate = now
            score = v
            smooth = smooth.map { $0 + (v - $0) * 0.6 } ?? v
            slow = slow.map { $0 + (v - $0) * 0.15 } ?? v
            if baseline == nil {
                baselineSamples.append(v)
                if baselineSamples.count >= 3 { baseline = baselineSamples.reduce(0, +) / Double(baselineSamples.count) }
            }
            if let s = smooth, baseline != nil {
                if let b = best {
                    if s > b.value + metric.deadband / 2 { best = (s, now); if soundOn { tone.chirp() } }
                } else {
                    best = (s, now)
                }
            }
        }
        history.append((now, v))
        history.removeAll { now.timeIntervalSince($0.t) > 120 }
        updateTone()
    }

    private func updateTone() {
        guard let s = smooth else { diff = 0; tone.set(.silent); return }
        let ref = mode == .baseline ? (baseline ?? s) : (slow ?? s)
        diff = s - ref
        guard soundOn, running else { tone.set(.silent); return }
        let x = min(abs(diff) / metric.fullScale, 1)
        if diff > metric.deadband {
            tone.set(.beep(freq: 650 + x * 900, rate: 2 + x * 6))
        } else if diff < -metric.deadband {
            tone.set(.sink(freq: 300 - x * 140))
        } else {
            tone.set(.silent)
        }
    }

    func format(_ v: Double?) -> String {
        guard let v else { return "–" }
        return metric == .combined ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}

// MARK: - Ablak

struct VarioView: View {
    @EnvironmentObject var scanner: ScanEngine
    @StateObject private var vario = SignalVario()
    @State private var userStopped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "dot.radiowaves.up.forward").foregroundStyle(Theme.cyan)
                Text(tr("Helykereső")).font(.system(size: 18, weight: .bold))
                Spacer()
                if vario.running {
                    Label(vario.updateEvery.map { tr("a router ~\(String(format: "%.0f", max(1, $0))) mp-enként frissít") } ?? tr("mérés…"),
                          systemImage: "waveform").font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
            }

            switch scanner.routerState {
            case .connected: EmptyView()
            case .error:
                Label(tr("A router most nem válaszol, újrapróbálom… (áthelyezés közben ez normális)"), systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(Theme.orange).font(.system(size: 12))
            case .unknown:
                Label(tr("Kapcsolódás a routerhez…"), systemImage: "hourglass").foregroundStyle(Theme.dim).font(.system(size: 12))
            default:
                Label(tr("Ehhez be kell jelentkezni a routerbe (Router kártya → Bejelentkezés)."), systemImage: "lock").foregroundStyle(Theme.orange)
            }

            HStack(alignment: .center, spacing: 22) {
                VarioBar(diff: vario.diff, scale: vario.metric.fullScale, deadband: vario.metric.deadband)
                    .frame(width: 34, height: 190)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verdict).font(.system(size: 15, weight: .semibold)).foregroundStyle(verdictColor)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(vario.format(vario.smooth)).font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(vario.metric.unit).font(.system(size: 16)).foregroundStyle(Theme.dim)
                    }
                    Text(diffText).font(.system(size: 14, weight: .medium)).foregroundStyle(verdictColor).monospacedDigit()
                    HStack(spacing: 14) {
                        Text(tr("Kiinduló: \(vario.format(vario.baseline))"))
                        if let b = vario.best {
                            Text(tr("Legjobb: \(vario.format(b.value)) (\(b.at.formatted(date: .omitted, time: .standard)))"))
                        }
                    }
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).monospacedDigit()
                    if vario.usingLTE {
                        Text(tr("Nincs 5G jel, a 4G értékeit mutatom.")).font(.system(size: 11.5)).foregroundStyle(Theme.orange)
                    }
                    if vario.noData && vario.running {
                        Text(tr("Nem jön adat a routertől…")).font(.system(size: 11.5)).foregroundStyle(Theme.orange)
                    }
                }
                Spacer()
            }

            chart.frame(height: 130)

            if let m = vario.info { details(m) }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(tr("Mérőszám")).foregroundStyle(Theme.dim)
                    Picker("", selection: $vario.metric) {
                        ForEach(SignalVario.Metric.allCases) { Text(trKey($0.rawValue)).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                GridRow {
                    Text(tr("Hang")).foregroundStyle(Theme.dim)
                    Picker("", selection: $vario.mode) {
                        ForEach(SignalVario.Mode.allCases) { Text(trKey($0.rawValue)).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                GridRow {
                    Toggle(tr("Hang"), isOn: $vario.soundOn).toggleStyle(.switch).controlSize(.small)
                    Slider(value: $vario.volume, in: 0.05...1) { Text(tr("Hangerő")) }.disabled(!vario.soundOn)
                }
            }

            HStack {
                Button(tr("Ez a kiinduló hely")) { vario.setBaselineHere() }.disabled(vario.smooth == nil)
                Button(tr("Legjobb nullázása")) { vario.resetBest() }.disabled(vario.best == nil)
                Spacer()
                if vario.running {
                    Button(tr("Leállítás")) { userStopped = true; vario.stop() }
                } else {
                    Button(tr("Indítás")) { userStopped = false; vario.start(scanner) }.buttonStyle(.borderedProminent)
                }
            }

            Text(help).font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(minWidth: 560, minHeight: 700)
        .background(Theme.bg)
        .onAppear { if case .connected = scanner.routerState { vario.start(scanner) } }
        .onReceive(scanner.$routerState) { st in
            // ha az ablak a router bejelentkezése előtt nyílt meg (pl. app indításkor visszaállítva)
            switch st {
            case .connected, .error: if !vario.running, !userStopped { vario.start(scanner) }
            default: break
            }
        }
        .onDisappear { vario.stop() }
    }

    private var help: String {
        tr("Így használd: indítás után 3 mérésből beállítja a kiinduló helyet. Utána lassan mozgasd a routert (10–30 cm-es lépésekkel), és minden helyen várj 3–5 másodpercet, mert a router csak pár másodpercenként frissíti a mért jelet. Csipogás: jobb hely (minél magasabb és sűrűbb, annál jobb). Mély búgás: rosszabb hely. Csend: kb. ugyanolyan. Új rekordnál dupla csippanás. Ha a routert áthelyezéshez ki kell húzni, újraindul, ez 1–3 perc.")
            + "\n" + tr("A „Kombinált” a jelerősséget (RSRP) és a jelminőséget (SINR) fele-fele arányban súlyozza; a sebességet leginkább a SINR határozza meg.")
    }

    private var verdict: String {
        guard vario.smooth != nil else { return vario.running ? tr("Mérés…") : tr("Áll") }
        if vario.baseline == nil && vario.mode == .baseline { return tr("Kiinduló hely mérése…") }
        if vario.diff > vario.metric.deadband { return vario.mode == .baseline ? tr("Jobb hely") : tr("Javul") }
        if vario.diff < -vario.metric.deadband { return vario.mode == .baseline ? tr("Rosszabb hely") : tr("Romlik") }
        return tr("Kb. ugyanolyan")
    }

    private var verdictColor: Color {
        if vario.diff > vario.metric.deadband { return Theme.green }
        if vario.diff < -vario.metric.deadband { return Theme.orange }
        return Theme.dim
    }

    private var diffText: String {
        let d = vario.diff
        let tiny = vario.metric == .combined ? abs(d) < 0.5 : abs(d) < 0.05
        let s = tiny ? "±0" : (vario.metric == .combined ? String(format: "%+.0f", d) : String(format: "%+.1f", d))
        return "\(s) \(vario.metric.unit) " + (vario.mode == .baseline ? tr("a kiindulóhoz képest") : tr("az utóbbi másodpercekhez képest"))
    }

    private var chart: some View {
        let pts = vario.history
        return Chart {
            ForEach(Array(pts.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value(tr("Idő"), p.t), y: .value(tr("Érték"), p.v))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(Theme.cyan)
            }
            if let b = vario.baseline {
                RuleMark(y: .value(tr("Kiinduló"), b)).foregroundStyle(.white.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let b = vario.best {
                RuleMark(y: .value(tr("Legjobb"), b.value)).foregroundStyle(Theme.green.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis { AxisMarks(values: .stride(by: .second, count: 30)) { _ in AxisGridLine().foregroundStyle(.white.opacity(0.08)) } }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func details(_ m: MobileInfo) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text("RSRP").foregroundStyle(Theme.dim)
                Text("SINR").foregroundStyle(Theme.dim)
                Text("RSRQ").foregroundStyle(Theme.dim)
                Text(tr("Cella")).foregroundStyle(Theme.dim)
            }
            if m.nr.hasData { row("5G", m.nr) }
            if m.lte.hasData { row("4G", m.lte) }
        }
        .font(.system(size: 12)).monospacedDigit()
    }

    private func row(_ name: String, _ c: CellSignal) -> some View {
        GridRow {
            Text(name).bold()
            Text(c.rsrp.map { String(format: "%.1f dBm", $0) } ?? "–")
            Text(c.snr.map { String(format: "%.1f dB", $0) } ?? "–")
            Text(c.rsrq.map { String(format: "%.1f dB", $0) } ?? "–")
            Text([c.band, c.pci.map { "PCI \($0)" }].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Theme.dim)
        }
    }
}

/// Függőleges variométer-sáv: felfelé zöld (jobb), lefelé narancs (rosszabb).
struct VarioBar: View {
    var diff: Double
    var scale: Double
    var deadband: Double

    var body: some View {
        GeometryReader { g in
            let h = g.size.height / 2
            let x = min(abs(diff) / scale, 1)
            let len = h * x
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06))
                Rectangle().fill(Color.white.opacity(0.25)).frame(height: 1).offset(y: h)
                Rectangle().fill(Color.white.opacity(0.05)).frame(height: h * min(deadband / scale, 1) * 2)
                    .offset(y: h - h * min(deadband / scale, 1))
                if diff > 0 {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.green.gradient).frame(height: len).offset(y: h - len)
                } else if diff < 0 {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.orange.gradient).frame(height: len).offset(y: h)
                }
            }
            .animation(.easeOut(duration: 0.4), value: diff)
        }
    }
}
