import SwiftUI

// MARK: - Netfigyelő és 5G-jel előzmények
//
// 5 másodpercenként pingeli az internetet (1.1.1.1, 8.8.8.8) és a routert.
// Kiesés: legalább két egymást követő sikertelen kör (~10 mp). Ha a router sem válaszol,
// az helyi (WiFi / router) hiba, nem internetkiesés.
// Tárolás: ~/Library/Application Support/NetRadar/history/ — percenkénti ping-összesítő,
// 30 másodperces jel-átlag (napi .jsonl fájlok), kiesések és cellaváltások (.json). 30 napig.

struct PingPoint: Codable {
    var t: Date
    var avg: Double?
    var max: Double?
    var loss: Double      // 0…1
    var n: Int
}

struct SignalPoint: Codable {
    var t: Date
    var r5: Double?, s5: Double?, q5: Double?
    var r4: Double?, s4: Double?, q4: Double?
    var pci5: String?, cell4: String?, link: String?
}

struct Outage: Codable, Identifiable {
    enum Kind: String, Codable { case internet, router }
    var id = UUID()
    var start: Date
    var end: Date?
    var kind: Kind
    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }
    var label: String { kind == .internet ? tr("Internet kiesés") : tr("Router / WiFi nem elérhető") }
}

struct CellChange: Codable, Identifiable {
    var id = UUID()
    var t: Date
    var text: String
}

@MainActor
final class NetHistory: ObservableObject {
    static let shared = NetHistory()

    @Published private(set) var pings: [PingPoint] = []
    @Published private(set) var signals: [SignalPoint] = []
    @Published private(set) var outages: [Outage] = []
    @Published private(set) var cellChanges: [CellChange] = []
    /// Az utolsó óra 5 másodperces mérései (a kártya kis grafikonjához).
    @Published private(set) var recent: [(t: Date, ms: Double?)] = []
    @Published private(set) var latency: Double?
    @Published private(set) var routerReachable = true

    var gateway: String?

    private var timer: Timer?
    private var started = false
    private var checking = false
    private var fails = 0
    private var firstFail: Date?
    private var lastCheck = Date.distantPast
    private var settleUntil = Date.distantPast
    private var pingBucket: [Double?] = []
    private var pingBucketStart: Date?
    private var sigBucket: [MobileInfo] = []
    private var sigBucketStart: Date?
    private var lastCell: (pci5: String?, cell4: String?)?

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetRadar/history", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static let enc: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
    private static let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    var openOutage: Outage? { outages.last.flatMap { $0.end == nil ? $0 : nil } }

    func start() {
        guard !started else { return }
        started = true
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.check() }
        }
        Task { await check() }
    }

    // MARK: Mérés

    private nonisolated static func ping(_ host: String) async -> Double? {
        let out = await Shell.run("/sbin/ping", ["-n", "-c", "1", "-W", "2000", host], timeout: 4)
        guard let r = out.range(of: #"time=([0-9.]+)"#, options: .regularExpression) else { return nil }
        return Double(out[r].dropFirst(5))
    }

    private func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let now = Date()
        // alvásból ébredés után a hálózatnak idő kell: ezalatt nem számolunk kiesést
        if now.timeIntervalSince(lastCheck) > 30 { settleUntil = now.addingTimeInterval(25); fails = 0; firstFail = nil }
        lastCheck = now

        let gw = gateway
        async let a = Self.ping("1.1.1.1")
        async let b = Self.ping("8.8.8.8")
        async let g: Double? = gw != nil ? Self.ping(gw!) : nil
        let ra = await a, rb = await b, rg = await g
        let net = [ra, rb].compactMap { $0 }.min()
        let gwOK = gw == nil || rg != nil
        routerReachable = gwOK
        latency = net

        recent.append((now, net))
        recent.removeAll { now.timeIntervalSince($0.t) > 3600 }
        addPing(net, at: now)

        if net == nil {
            fails += 1
            if firstFail == nil { firstFail = now }
            if fails >= 2, openOutage == nil, now >= settleUntil {
                outages.append(Outage(start: firstFail ?? now, end: nil, kind: gwOK ? .internet : .router))
                saveEvents()
            }
        } else {
            fails = 0
            firstFail = nil
            if let i = outages.indices.last, outages[i].end == nil {
                outages[i].end = now
                saveEvents()
            }
        }
    }

    private func addPing(_ ms: Double?, at now: Date) {
        let minute = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60)
        if let s = pingBucketStart, s != minute, !pingBucket.isEmpty {
            let ok = pingBucket.compactMap { $0 }
            let p = PingPoint(t: s, avg: ok.isEmpty ? nil : ok.reduce(0, +) / Double(ok.count), max: ok.max(),
                              loss: Double(pingBucket.count - ok.count) / Double(pingBucket.count), n: pingBucket.count)
            pings.append(p)
            append(p, file: "ping")
            pingBucket = []
            trim()
        }
        pingBucketStart = minute
        pingBucket.append(ms)
    }

    /// A ScanEngine hívja minden mobiladat-frissítéskor (~5 mp).
    func recordSignal(_ m: MobileInfo) {
        let now = Date()
        // cellaváltás
        let cell = (pci5: m.nr.pci, cell4: m.lte.cellID)
        if let last = lastCell {
            var parts: [String] = []
            if let o = last.pci5, let n = cell.pci5, o != n { parts.append(tr("5G cella (PCI) \(o) → \(n)")) }
            if last.pci5 != nil, cell.pci5 == nil { parts.append(tr("5G jel elveszett")) }
            if last.pci5 == nil, let n = cell.pci5 { parts.append(tr("5G jel megjött (PCI \(n))")) }
            if let o = last.cell4, let n = cell.cell4, o != n { parts.append(tr("4G cella \(o) → \(n)")) }
            if !parts.isEmpty {
                cellChanges.append(CellChange(t: now, text: parts.joined(separator: ", ")))
                saveEvents()
            }
        }
        lastCell = cell

        if let s = sigBucketStart, now.timeIntervalSince(s) >= 30, !sigBucket.isEmpty {
            func avg(_ k: (MobileInfo) -> Double?) -> Double? {
                let v = sigBucket.compactMap(k)
                return v.isEmpty ? nil : (v.reduce(0, +) / Double(v.count) * 10).rounded() / 10
            }
            let last = sigBucket.last!
            let p = SignalPoint(t: s, r5: avg { $0.nr.rsrp }, s5: avg { $0.nr.snr }, q5: avg { $0.nr.rsrq },
                                r4: avg { $0.lte.rsrp }, s4: avg { $0.lte.snr }, q4: avg { $0.lte.rsrq },
                                pci5: last.nr.pci, cell4: last.lte.cellID, link: last.linkType)
            signals.append(p)
            append(p, file: "signal")
            sigBucket = []
            sigBucketStart = nil
        }
        if sigBucketStart == nil { sigBucketStart = now }
        sigBucket.append(m)
    }

    // MARK: Tárolás

    private func append<T: Encodable>(_ v: T, file: String) {
        guard var line = try? Self.enc.encode(v) else { return }
        line.append(0x0A)
        let url = dir.appendingPathComponent("\(file)-\(Self.dayFmt.string(from: Date())).jsonl")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: url)
        }
    }

    private struct Events: Codable { var outages: [Outage]; var cells: [CellChange] }

    private func saveEvents() {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        outages.removeAll { ($0.end ?? Date()) < cutoff }
        cellChanges.removeAll { $0.t < cutoff }
        if let d = try? Self.enc.encode(Events(outages: outages, cells: cellChanges)) {
            try? d.write(to: dir.appendingPathComponent("events.json"), options: .atomic)
        }
    }

    private func load() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let keepFrom = Date().addingTimeInterval(-7 * 86400)
        let deleteBefore = Self.dayFmt.string(from: Date().addingTimeInterval(-30 * 86400))
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where f.pathExtension == "jsonl" {
            let name = f.deletingPathExtension().lastPathComponent
            let day = String(name.suffix(10))
            if day < deleteBefore { try? fm.removeItem(at: f); continue }
            guard day >= Self.dayFmt.string(from: keepFrom), let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let d = Data(line.utf8)
                if name.hasPrefix("ping-"), let p = try? Self.dec.decode(PingPoint.self, from: d) { pings.append(p) }
                if name.hasPrefix("signal-"), let p = try? Self.dec.decode(SignalPoint.self, from: d) { signals.append(p) }
            }
        }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("events.json")),
           let e = try? Self.dec.decode(Events.self, from: d) {
            outages = e.outages
            cellChanges = e.cells
            // ha az app egy kiesés közben állt le, a kiesést az utolsó mérésnél zárjuk le
            if let i = outages.indices.last, outages[i].end == nil {
                outages[i].end = pings.last.map { $0.t.addingTimeInterval(60) } ?? outages[i].start
            }
        }
        trim()
    }

    private func trim() {
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        if let f = pings.first, f.t < cutoff { pings.removeAll { $0.t < cutoff } }
        if let f = signals.first, f.t < cutoff { signals.removeAll { $0.t < cutoff } }
    }

    // MARK: Összesítés egy időszakra

    struct Summary {
        var availability: Double?     // 0…1
        var outageCount: Int
        var outageTime: TimeInterval
        var avgLatency: Double?
        var maxLatency: Double?
        var avgR5: Double?, avgS5: Double?
        var cellChanges: Int
    }

    func summary(since: Date) -> Summary {
        let now = Date()
        let ps = pings.filter { $0.t >= since }
        let monitoredFrom = max(since, ps.first?.t ?? recent.first?.t ?? now)
        let os = outages.filter { $0.kind == .internet && ($0.end ?? now) > since }
        let down = os.reduce(0.0) { $0 + (($1.end ?? now).timeIntervalSince(max($1.start, since))) }
        let span = now.timeIntervalSince(monitoredFrom)
        let lat = ps.compactMap(\.avg)
        let ss = signals.filter { $0.t >= since }
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        return Summary(availability: span > 60 ? max(0, 1 - down / span) : nil,
                       outageCount: os.count, outageTime: down,
                       avgLatency: mean(lat), maxLatency: ps.compactMap(\.max).max(),
                       avgR5: mean(ss.compactMap(\.r5)), avgS5: mean(ss.compactMap(\.s5)),
                       cellChanges: cellChanges.filter { $0.t >= since }.count)
    }
}

enum DurationFmt {
    static func short(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return tr("\(s) mp") }
        if s < 3600 { return tr("\(s / 60) p \(s % 60) mp") }
        return tr("\(s / 3600) ó \((s % 3600) / 60) p")
    }
}
