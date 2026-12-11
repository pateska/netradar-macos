import SwiftUI
import Charts

struct SidePanel: View {
    @EnvironmentObject var scanner: ScanEngine
    @EnvironmentObject var traffic: TrafficMonitor
    @State private var vendorMessage: String?
    @State private var updatingVendors = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                UpdateBanner()
                ConnectivityCard()
                if let m = scanner.mobile { MobileCard(info: m) }
                if let p = scanner.dataPlan { DataPlanCard(plan: p) }
                trafficCard
                TopTalkersCard()
                if !scanner.wifi.isEmpty { WifiCard() }
                RouterCard()
                networkCard
                summaryCard
                settingsCard
                MCPSettings()
            }
        }
        .scrollIndicators(.never)
    }

    private var networkCard: some View {
        Card(title: tr("HÁLÓZAT")) {
            if let i = scanner.info {
                info(tr("Interfész"), i.name)
                info(tr("Saját IP"), i.ip)
                info(tr("Saját MAC"), i.mac.uppercased())
                info(tr("Alhálózat"), i.cidr)
                info(tr("Router"), i.gateway ?? "–")
            } else {
                Text(tr("Nincs kapcsolat")).foregroundStyle(Theme.dim)
            }
        }
    }

    /// Ha be vagyunk jelentkezve a routerbe: a teljes internetforgalom; különben ennek a Macnek a forgalma.
    private var trafficCard: some View {
        let st = scanner.routerStatus
        let useRouter = st?.wanDown != nil && !scanner.wanHistory.isEmpty
        let down = useRouter ? (st?.wanDown ?? 0) * 8 / 1_000_000 : traffic.down
        let up = useRouter ? (st?.wanUp ?? 0) * 8 / 1_000_000 : traffic.up
        let history = useRouter ? scanner.wanHistory : traffic.history
        return Card(title: useRouter ? tr("INTERNET FORGALOM · TELJES HÁLÓZAT") : tr("ADATFORGALOM · EZ A MAC")) {
            HStack(alignment: .firstTextBaseline) {
                big(Fmt.mbit(down), tr("Mbit/s ↓"), Theme.cyan)
                Spacer()
                big(Fmt.mbit(up), tr("Mbit/s ↑"), Theme.green)
            }
            Chart(history) { s in
                AreaMark(x: .value(tr("idő"), s.time), y: .value("le", s.down), series: .value("s", "le"))
                    .foregroundStyle(Theme.cyan.opacity(0.25))
                    .interpolationMethod(.monotone)
                LineMark(x: .value(tr("idő"), s.time), y: .value("le", s.down), series: .value("s", "le"))
                    .foregroundStyle(Theme.cyan)
                    .interpolationMethod(.monotone)
                LineMark(x: .value(tr("idő"), s.time), y: .value("fel", s.up), series: .value("s", "fel"))
                    .foregroundStyle(Theme.green)
                    .interpolationMethod(.monotone)
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                    AxisValueLabel().font(.system(size: 9))
                }
            }
            .frame(height: 90)
            if useRouter, let st {
                info(tr("Csúcs"), "↓ \(Fmt.rate(st.wanMaxDown))  ↑ \(Fmt.rate(st.wanMaxUp))")
                info(tr("Összesen (\(Fmt.duration(st.uptime)))"), "↓ \(Fmt.bytes(st.wanTotalDown))  ↑ \(Fmt.bytes(st.wanTotalUp))")
            } else {
                Text(tr("Munkamenet: ↓ \(Fmt.bytes(traffic.sessionDown))  ↑ \(Fmt.bytes(traffic.sessionUp))"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.dim)
            }
        }
    }

    private var summaryCard: some View {
        let online = scanner.online
        return Card(title: tr("ÖSSZESÍTÉS")) {
            info(tr("Online"), "\(online.count)")
            info(tr("Új (24 órán belül)"), "\(online.filter(\.isNew).count)")
            info(tr("Privát MAC-cel"), "\(online.filter(\.isRandomMAC).count)")
            info(tr("Név nélkül"), "\(online.filter { $0.resolvedName == nil && $0.customName == nil && !$0.isSelf }.count)")
            info(tr("Ismert, most offline"), "\(scanner.devices.filter { !$0.isOnline }.count)")
        }
    }

    private var settingsCard: some View {
        Card(title: tr("BEÁLLÍTÁSOK")) {
            Picker(tr("Automatikus frissítés"), selection: $scanner.autoRefreshMinutes) {
                Text(tr("Ki")).tag(0)
                Text(tr("1 perc")).tag(1)
                Text(tr("2 perc")).tag(2)
                Text(tr("5 perc")).tag(5)
                Text(tr("15 perc")).tag(15)
            }
            .font(.system(size: 12))

            LanguagePicker().font(.system(size: 12))

            ExtraSettings()

            Text(tr("Gyártói adatbázis: \(scanner.vendorCount) MAC-előtag"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.dim)
            Button(updatingVendors ? tr("Letöltés…") : tr("Frissítés az IEEE-ről")) {
                updatingVendors = true
                Task {
                    vendorMessage = await scanner.updateVendorDatabase()
                    updatingVendors = false
                }
            }
            .disabled(updatingVendors)
            .controlSize(.small)
            if let m = vendorMessage {
                Text(m).font(.system(size: 11)).foregroundStyle(Theme.dim)
            }
            Button(tr("Offline eszközök elfelejtése")) { scanner.forgetOffline() }
                .controlSize(.small)
        }
    }

    private func info(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Theme.dim)
            Spacer()
            Text(v).monospacedDigit().textSelection(.enabled)
        }
        .font(.system(size: 12.5))
    }

    private func big(_ v: String, _ unit: String, _ c: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(v).font(.system(size: 30, weight: .light)).monospacedDigit().foregroundStyle(c)
            Text(unit).font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
    }
}
