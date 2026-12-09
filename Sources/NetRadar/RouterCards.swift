import SwiftUI

// MARK: - 5G kártya

struct MobileCard: View {
    let info: MobileInfo
    @State private var showRaw = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Card(title: tr("MOBILHÁLÓZAT · \(info.linkType ?? "–")")) {
            HStack(alignment: .center, spacing: 14) {
                SignalBars(bars: info.primary.bars, color: info.primary.color)
                    .frame(width: 44, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.primary.quality)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(info.primary.color)
                    Text([info.operatorName, info.roaming ? "roaming" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.dim)
                }
            }

            if info.nr.hasData { cell("5G", info.nr) }
            if info.lte.hasData { cell("4G", info.lte) }

            if let ca = info.carrierAggregation {
                HStack(alignment: .top) {
                    Text(tr("Sávösszevonás")).foregroundStyle(Theme.dim)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ca).monospaced()
                        if let mhz = info.totalBandwidthMHz {
                            Text(tr("\(mhz) MHz letöltési sáv")).foregroundStyle(Theme.dim)
                        }
                    }
                }
                .font(.system(size: 11.5))
            }
            if let ip = info.wanIP {
                row(tr("Mobil IP"), ip)
            }

            HStack {
                Button { openWindow(id: "vario") } label: { Label(tr("Helykereső"), systemImage: "dot.radiowaves.up.forward") }
                Button { openWindow(id: "history") } label: { Label(tr("Előzmények"), systemImage: "chart.xyaxis.line") }
            }
            .controlSize(.small)

            DisclosureGroup(tr("Minden adat"), isExpanded: $showRaw) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(info.raw.enumerated()), id: \.offset) { _, kv in
                        HStack(alignment: .top) {
                            Text(kv.path).foregroundStyle(Theme.dim)
                            Spacer()
                            Text(kv.value).textSelection(.enabled)
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                    }
                }
                .padding(.top, 4)
            }
            .font(.system(size: 11.5))
        }
    }

    private func cell(_ label: String, _ c: CellSignal) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .heavy))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(c.color.opacity(0.18), in: Capsule())
                    .foregroundStyle(c.color)
                Text(c.band ?? "").font(.system(size: 12, weight: .semibold))
                Spacer()
                SignalBars(bars: c.bars, color: c.color).frame(width: 22, height: 14)
            }
            HStack(spacing: 0) {
                metric("RSRP", c.rsrp, tr("dBm"), help: tr("Jelerősség. -80 felett kiváló, -100 alatt gyenge."))
                metric("RSRQ", c.rsrq, tr("dB"), help: tr("Jelminőség. -10 felett jó, -15 alatt gyenge."))
                metric("SNR", c.snr, tr("dB"), help: tr("Jel/zaj viszony. 10 felett jó, 0 alatt gyenge."))
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
    }

    private func metric(_ name: String, _ v: Double?, _ unit: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.dim)
            Text(v.map { String(format: "%.0f", $0) } ?? "–")
                .font(.system(size: 15, weight: .medium)).monospacedDigit()
            + Text(" \(unit)").font(.system(size: 9.5)).foregroundColor(Theme.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Theme.dim)
            Spacer()
            Text(v).monospacedDigit().textSelection(.enabled)
        }
        .font(.system(size: 11.5))
    }
}

struct SignalBars: View {
    let bars: Int
    let color: Color
    var body: some View {
        GeometryReader { g in
            HStack(alignment: .bottom, spacing: g.size.width * 0.08) {
                ForEach(0..<4) { i in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i < bars ? color : Color.white.opacity(0.15))
                        .frame(height: g.size.height * CGFloat(i + 1) / 4)
                }
            }
        }
    }
}

// MARK: - Legnagyobb forgalmazók

struct TopTalkersCard: View {
    @EnvironmentObject var scanner: ScanEngine

    var body: some View {
        let top = scanner.online.filter { $0.trafficTotal > 0 }
            .sorted { $0.trafficTotal > $1.trafficTotal }
            .prefix(6)
        let maxV = top.first?.trafficTotal ?? 1
        if scanner.routerStatus != nil {
            Card(title: tr("KI FORGALMAZ MOST")) {
                if top.isEmpty {
                    Text(tr("Jelenleg nincs számottevő forgalom."))
                        .font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                }
                ForEach(Array(top)) { d in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: d.kind.symbol).frame(width: 16).foregroundStyle(Theme.dim)
                            Text(d.displayName).lineLimit(1)
                            Spacer()
                            Text("↓ \(Fmt.rate(d.routerDown))").foregroundStyle(Theme.cyan)
                        }
                        .font(.system(size: 11.5))
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.06))
                                Capsule()
                                    .fill(LinearGradient(colors: [Theme.cyan, Theme.green], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(3, g.size.width * d.trafficTotal / maxV))
                            }
                        }
                        .frame(height: 4)
                    }
                    .help("↓ \(Fmt.rate(d.routerDown)) · ↑ \(Fmt.rate(d.routerUp))")
                }
            }
        }
    }
}
