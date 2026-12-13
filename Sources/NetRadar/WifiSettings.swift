import SwiftUI
import CoreImage.CIFilterBuiltins

// MARK: - A router WiFi hálózatai (csak olvasás)

struct WifiNetwork: Identifiable, Hashable {
    var id: String { ifname }
    var ifname: String
    var connection: ConnectionType
    var ssid: String
    var password: String
    var encryption: String
    var enabled: Bool
    var hidden: Bool
    var channel: Int?
    var autoChannel: Bool
    var bandwidth: String?     // MHz, nil = automatikus
    var txPower: String?
    var wifi6: Bool
    /// A routertől kapott választható csatornák és a hozzájuk engedett sávszélességek (MHz). 0 = automatikus.
    var channels: [(channel: Int, widths: [String])] = []
    var ssidLimit: Int = 32

    static func == (a: WifiNetwork, b: WifiNetwork) -> Bool {
        a.ifname == b.ifname && a.ssid == b.ssid && a.password == b.password && a.encryption == b.encryption &&
        a.enabled == b.enabled && a.hidden == b.hidden && a.channel == b.channel && a.autoChannel == b.autoChannel &&
        a.bandwidth == b.bandwidth && a.txPower == b.txPower
    }
    func hash(into h: inout Hasher) { h.combine(ifname) }

    /// A router `set_all_wifi` mezőinek értékei.
    var formChannel: String { autoChannel ? "0" : String(channel ?? 0) }
    var formBandwidth: String { bandwidth ?? "0" }

    var securityLabel: String {
        switch encryption.lowercased() {
        case "psk2": return "WPA2"
        case "psk", "psk1": return "WPA"
        case "mixed-psk", "psk-mixed": return "WPA/WPA2"
        case "sae", "ccmp": return "WPA3"
        case "sae-mixed", "psk2+sae", "psk2+ccmp": return "WPA2/WPA3"
        case "none", "": return tr("Nyílt")
        default: return encryption.uppercased()
        }
    }

    var txLabel: String? {
        switch txPower?.lowercased() {
        case "max": return tr("Max. adóteljesítmény")
        case "mid": return tr("Közepes adóteljesítmény")
        case "min": return tr("Alacsony adóteljesítmény")
        default: return nil
        }
    }

    /// Részletek egy sorban, pl. „Ch 48 · 160 MHz · WPA2 · WiFi 6”.
    var details: String {
        var p: [String] = []
        if let channel { p.append(tr("Ch \(channel)\(autoChannel ? " (auto)" : "")")) }
        if let bandwidth { p.append(tr("\(bandwidth) MHz")) } else if connection != .guest { p.append(tr("auto sáv")) }
        p.append(securityLabel)
        if wifi6 { p.append(tr("WiFi 6")) }
        if hidden { p.append(tr("rejtett")) }
        return p.joined(separator: " · ")
    }

    /// Szabványos WiFi QR tartalom (iOS/Android kamera felismeri).
    var qrPayload: String {
        func esc(_ s: String) -> String {
            var o = ""
            for c in s { if "\\;,\":".contains(c) { o.append("\\") }; o.append(c) }
            return o
        }
        let t = securityLabel == tr("Nyílt") ? "nopass" : "WPA"
        return "WIFI:T:\(t);S:\(esc(ssid));P:\(esc(password));H:\(hidden ? "true" : "false");;"
    }

    /// `wifi_diag_detail_all` (vendéghálózattal együtt) + `wifi_detail_all` (pontos csatorna).
    static func parse(diag: [String: Any]?, detail: [String: Any]?) -> [WifiNetwork] {
        let primary = (diag?["info"] as? [[String: Any]]) ?? (detail?["info"] as? [[String: Any]]) ?? []
        let extra = Dictionary((detail?["info"] as? [[String: Any]] ?? []).compactMap { e in
            (e["ifname"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        return primary.compactMap { e in
            guard let ifname = e["ifname"] as? String, let rawSSID = e["ssid"] as? String else { return nil }
            let more = extra[ifname] ?? [:]
            let ssid = rawSSID.trimmingCharacters(in: .whitespaces)
            let iftype = JSONValue.double(e["iftype"]).map(Int.init)
            let conn: ConnectionType
            switch iftype {
            case 1: conn = .ghz24
            case 2: conn = .ghz5
            case 3: conn = .guest
            default:
                conn = ifname == "wl14" ? .guest : (ssid.hasSuffix("5G") || ifname == "wl0") ? .ghz5 : .ghz24
            }
            let ci = (more["channelInfo"] ?? e["channelInfo"]) as? [String: Any] ?? [:]
            let set = (more["channel"] ?? e["channel"]).map { "\($0)" } ?? ""
            let bw = (ci["bandwidth"] as? String) ?? (e["bandwidth"] as? String)
            return WifiNetwork(
                ifname: ifname, connection: conn, ssid: ssid,
                password: e["password"] as? String ?? "",
                encryption: e["encryption"] as? String ?? "",
                enabled: (e["status"] as? String ?? "1") == "1",
                hidden: (e["hidden"] as? String) == "1",
                channel: JSONValue.double(ci["channel"]).map(Int.init),
                autoChannel: set == "0" || set == "auto",
                bandwidth: (bw == nil || bw == "0") ? nil : bw,
                txPower: e["txpwr"] as? String,
                wifi6: (e["ax"] as? String) == "1",
                channels: (more["available_channels"] as? [[String: Any]] ?? []).compactMap { c in
                    guard let ch = JSONValue.double(c["c"]).map(Int.init) else { return nil }
                    return (ch, (c["b"] as? [Any] ?? []).map { "\($0)" })
                },
                ssidLimit: JSONValue.double(more["ssid_len_limit"]).map(Int.init) ?? 32)
        }
        .sorted { $0.connection.order < $1.connection.order }
    }
}

extension ConnectionType {
    var order: Int {
        switch self { case .wired: 0; case .ghz24: 1; case .ghz5: 2; case .ghz6: 3; case .guest: 4 }
    }
}

enum QRCode {
    static func image(_ text: String, scale: CGFloat = 10) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: .init(scaleX: scale, y: scale)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

// MARK: - Oldalsó kártya

struct WifiCard: View {
    @EnvironmentObject var scanner: ScanEngine
    @State private var qrFor: WifiNetwork?
    @State private var editing: WifiNetwork?
    @State private var analyzing = false

    var body: some View {
        Card(title: tr("WIFI HÁLÓZATOK")) {
            ForEach(scanner.wifi) { w in
                row(w)
                if w.id != scanner.wifi.last?.id { Divider().overlay(Theme.stroke) }
            }
            if !scanner.wifi.isEmpty {
                Divider().overlay(Theme.stroke)
                WifiAnalyzerRow { analyzing = true }
            }
            if scanner.routerHardware != nil {
                Divider().overlay(Theme.stroke)
                MeshRows()
            }
            if !scanner.lanPorts.isEmpty {
                Divider().overlay(Theme.stroke)
                HStack(spacing: 8) {
                    Image(systemName: "cable.connector").foregroundStyle(Theme.blue)
                    Text(tr("LAN portok")).font(.system(size: 12))
                    if let me = scanner.info, ConnectionType.currentMac(interface: me.name) == .wired,
                       let bps = NetworkProbe.linkSpeed(me.name) {
                        Text("· Mac " + Fmt.linkSpeed(bps))
                            .font(.system(size: 11)).foregroundStyle(bps <= 100_000_000 ? Theme.orange : Theme.dim)
                            .lineLimit(1).fixedSize()
                            .help(tr("Ez a Mac ilyen sebességgel kapcsolódik a kábelen"))
                    }
                    Spacer()
                    ForEach(Array(scanner.lanPorts.enumerated()), id: \.offset) { i, up in
                        Text("\(i + 1)")
                            .font(.system(size: 11, weight: .bold)).monospacedDigit()
                            .frame(width: 22, height: 18)
                            .background((up ? Theme.green : Theme.dim).opacity(up ? 0.25 : 0.12),
                                        in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(up ? Theme.green : Theme.dim)
                            .help(portHelp(i, up))
                    }
                }
            }
        }
        .sheet(item: $qrFor) { WifiQRSheet(network: $0) }
        .sheet(item: $editing) { WifiEditSheet(network: $0).environmentObject(scanner) }
        .sheet(isPresented: $analyzing) { WifiAnalyzerSheet().environmentObject(scanner) }
    }

    private func portHelp(_ i: Int, _ up: Bool) -> String {
        var t = up ? tr("Port \(i + 1): kapcsolat van") : tr("Port \(i + 1): nincs bedugva")
        if let m = scanner.lanPortMax[safe: i], !m.isEmpty {
            t += " · " + tr("max. \(m.replacingOccurrences(of: "G", with: " Gbit/s").replacingOccurrences(of: "M", with: " Mbit/s"))")
        }
        return t
    }

    private func clients(_ w: WifiNetwork) -> Int {
        scanner.devices.filter { $0.isOnline && $0.connection == w.connection }.count
    }

    private func row(_ w: WifiNetwork) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: w.enabled ? "wifi" : "wifi.slash")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(w.enabled ? w.connection.color : Theme.dim)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(w.connection.label).font(.system(size: 11, weight: .bold)).foregroundStyle(w.connection.color)
                    if !w.enabled { Text("KIKAPCSOLVA").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.dim) }
                    else if w.connection != .guest || clients(w) > 0 {
                        Text(tr("\(clients(w)) eszköz")).font(.system(size: 10)).foregroundStyle(Theme.dim)
                    }
                }
                Text(w.ssid).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(w.details).font(.system(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(2)
            }
            Spacer(minLength: 0)
            if w.connection == .ghz24 || w.connection == .ghz5 {
                Button { editing = w } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 14))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.dim)
                .help(tr("Beállítások módosítása"))
            }
            Button { qrFor = w } label: {
                Image(systemName: "qrcode").font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.cyan)
            .help(tr("QR-kód a csatlakozáshoz"))
        }
        .opacity(w.enabled ? 1 : 0.7)
    }
}

struct WifiQRSheet: View {
    let network: WifiNetwork
    @Environment(\.dismiss) private var dismiss
    @State private var showPassword = false

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Label(network.connection.label, systemImage: "wifi").foregroundStyle(network.connection.color)
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button(tr("Kész")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let img = QRCode.image(network.qrPayload) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 240, height: 240)
                    .padding(14)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
            }
            Text(network.ssid).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
            HStack(spacing: 8) {
                Text(showPassword ? network.password : String(repeating: "•", count: min(max(network.password.count, 8), 16)))
                    .font(.system(size: 14, design: .monospaced))
                    .textSelection(.enabled)
                Button(showPassword ? tr("Elrejt") : tr("Jelszó mutatása")) { showPassword.toggle() }
                    .controlSize(.small)
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(network.password, forType: .string) } label: {
                    Image(systemName: "doc.on.doc")
                }
                .controlSize(.small)
                .help(tr("Jelszó másolása"))
            }
            Text(network.enabled
                 ? tr("Olvasd be a telefon kamerájával a csatlakozáshoz.")
                 : tr("Ez a hálózat most ki van kapcsolva a routerben, ezért a kód addig nem működik, amíg be nem kapcsolod."))
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
            Text(network.details).font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
        .padding(24)
        .frame(width: 380)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Szerkesztés (megerősítés után ír a routerbe)

struct WifiEditSheet: View {
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss
    let original: WifiNetwork
    @State private var draft: WifiNetwork
    @State private var showPassword = false
    @State private var confirming = false
    @State private var saving = false
    @State private var error: String?
    @State private var done: String?

    init(network: WifiNetwork, presetChannel: Int? = nil) {
        original = network
        var d = network
        if let c = presetChannel {
            d.autoChannel = false
            d.channel = c
            if let b = d.bandwidth, let allowed = d.channels.first(where: { $0.channel == c })?.widths, !allowed.contains(b) {
                d.bandwidth = nil
            }
        }
        _draft = State(initialValue: d)
    }

    private static let encryptions: [(String, String)] = [
        ("psk2", tr("WPA2 (ajánlott)")), ("psk2+ccmp", tr("WPA2/WPA3 vegyes")), ("ccmp", "WPA3"),
        ("mixed-psk", tr("WPA/WPA2 (régi eszközökhöz)")), ("none", tr("Nyílt – nincs jelszó")),
    ]
    private static let powers: [(String, String)] = [("max", tr("Magas")), ("mid", tr("Szabványos")), ("min", tr("Alacsony"))]

    /// Az adott csatornán választható sávszélességek ("0" = automatikus).
    private var widths: [String] {
        let ch = draft.autoChannel ? 0 : (draft.channel ?? 0)
        let list = draft.channels.first { $0.channel == ch }?.widths ?? draft.channels.first?.widths ?? ["20", "40"]
        return ["0"] + list.sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }
    }

    private var channelBinding: Binding<Int> {
        Binding(get: { draft.autoChannel ? 0 : (draft.channel ?? 0) },
                set: { v in
                    draft.autoChannel = v == 0
                    if v != 0 { draft.channel = v }
                    if !widths.contains(draft.formBandwidth) { draft.bandwidth = nil }
                })
    }

    private var problems: [String] {
        var p: [String] = []
        let ssid = draft.ssid.trimmingCharacters(in: .whitespaces)
        if ssid.isEmpty { p.append(tr("A hálózat neve nem lehet üres.")) }
        if ssid.utf8.count > draft.ssidLimit { p.append(tr("A név legfeljebb \(draft.ssidLimit) bájt lehet.")) }
        if draft.encryption != "none" && !(8...63).contains(draft.password.count) {
            p.append(tr("A jelszó 8–63 karakter legyen."))
        }
        if !widths.contains(draft.formBandwidth) { p.append(tr("Ezen a csatornán ez a sávszélesség nem választható.")) }
        return p
    }

    /// Emberi nyelvű lista a változásokról a megerősítéshez.
    private var changes: [String] {
        var c: [String] = []
        if draft.enabled != original.enabled { c.append(draft.enabled ? tr("Hálózat bekapcsolása") : tr("Hálózat KIKAPCSOLÁSA")) }
        if draft.ssid != original.ssid { c.append(tr("Név: \(original.ssid) → \(draft.ssid)")) }
        if draft.password != original.password { c.append(tr("Új jelszó")) }
        if draft.encryption != original.encryption { c.append(tr("Titkosítás: \(original.securityLabel) → \(draft.securityLabel)")) }
        if draft.formChannel != original.formChannel {
            c.append(tr("Csatorna: \(original.autoChannel ? "auto" : "\(original.channel ?? 0)") → \(draft.autoChannel ? "auto" : "\(draft.channel ?? 0)")"))
        }
        if draft.formBandwidth != original.formBandwidth {
            c.append(tr("Sávszélesség: \(original.bandwidth.map { tr("\($0) MHz") } ?? "auto") → \(draft.bandwidth.map { tr("\($0) MHz") } ?? "auto")"))
        }
        if draft.hidden != original.hidden { c.append(draft.hidden ? tr("Hálózat elrejtése") : tr("Hálózat láthatóvá tétele")) }
        if draft.txPower != original.txPower {
            let n = { (v: String?) in Self.powers.first { $0.0 == v }?.1 ?? v ?? "–" }
            c.append(tr("Adóteljesítmény: \(n(original.txPower)) → \(n(draft.txPower))"))
        }
        return c
    }

    private var affected: Int {
        scanner.devices.filter { $0.isOnline && $0.connection == original.connection }.count
    }

    private var thisMacOnIt: Bool {
        scanner.devices.contains { $0.isSelf && $0.connection == original.connection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(tr("WiFi \(original.connection.label)"), systemImage: "wifi")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(original.connection.color)
                Spacer()
                Toggle(tr("Bekapcsolva"), isOn: $draft.enabled).toggleStyle(.switch)
            }

            Form {
                TextField(tr("Hálózat neve (SSID)"), text: $draft.ssid)
                Picker(tr("Titkosítás"), selection: $draft.encryption) {
                    ForEach(Self.encryptions, id: \.0) { Text($0.1).tag($0.0) }
                    if !Self.encryptions.contains(where: { $0.0 == draft.encryption }) {
                        Text(draft.securityLabel).tag(draft.encryption)
                    }
                }
                if draft.encryption != "none" {
                    HStack {
                        Group {
                            if showPassword { TextField(tr("Jelszó"), text: $draft.password) }
                            else { SecureField(tr("Jelszó"), text: $draft.password) }
                        }
                        Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                    }
                }
                Picker(tr("Csatorna"), selection: channelBinding) {
                    Text(tr("Automatikus")).tag(0)
                    ForEach(draft.channels.map(\.channel).filter { $0 != 0 }, id: \.self) { c in
                        Text(original.connection == .ghz5 && (52...144).contains(c) ? "\(c)  (DFS)" : "\(c)").tag(c)
                    }
                }
                Picker(tr("Sávszélesség"), selection: Binding(get: { draft.formBandwidth },
                                                          set: { draft.bandwidth = $0 == "0" ? nil : $0 })) {
                    ForEach(widths, id: \.self) { Text($0 == "0" ? tr("Automatikus") : tr("\($0) MHz")).tag($0) }
                }
                Picker(tr("Adóteljesítmény"), selection: Binding(get: { draft.txPower ?? "max" }, set: { draft.txPower = $0 })) {
                    ForEach(Self.powers, id: \.0) { Text($0.1).tag($0.0) }
                }
                Toggle(tr("Hálózat elrejtése (nem látszik a listában)"), isOn: $draft.hidden)
            }
            .formStyle(.grouped)
            .disabled(saving)

            if draft.encryption == "none" || draft.encryption == "mixed-psk" {
                Label(tr("Ez gyengébb védelmet ad, a WPA2 ajánlott."), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.orange)
            }
            ForEach(problems, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(.red) }
            if let error { Label(error, systemImage: "xmark.octagon.fill").font(.system(size: 12)).foregroundStyle(.red) }
            if let done { Label(done, systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.green) }

            HStack {
                if saving { ProgressView().controlSize(.small); Text(tr("Mentés a routerbe…")).font(.system(size: 12)) }
                Spacer()
                Button(done == nil ? tr("Mégse") : tr("Bezárás")) { dismiss() }.keyboardShortcut(.cancelAction)
                if done == nil {
                    Button(tr("Mentés…")) { confirming = true }
                        .keyboardShortcut(.defaultAction)
                        .disabled(changes.isEmpty || !problems.isEmpty || saving)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .confirmationDialog(tr("Módosítod a routerben a WiFi beállításait?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(draft.enabled ? tr("Alkalmazás a routerben") : tr("Hálózat kikapcsolása"), role: draft.enabled ? nil : .destructive) {
                Task { await save() }
            }
            Button(tr("Mégse"), role: .cancel) {}
        } message: {
            Text(confirmText)
        }
    }

    private var confirmText: String {
        var t = changes.map { "• \($0)" }.joined(separator: "\n")
        t += tr("\n\nA router újraindítja a WiFit: a vezeték nélküli eszközök (most \(affected) ezen a sávon) kb. 30 másodpercre lecsatlakoznak.")
        if draft.ssid != original.ssid || draft.password != original.password || draft.encryption != original.encryption {
            t += tr(" Az új névvel vagy jelszóval minden eszközön újra be kell majd jelentkezni, az okoseszközöket (izzók, kamerák, etető) egyenként újra kell párosítani.")
        }
        if thisMacOnIt { t += tr("\n\nEz a Mac is ezen a hálózaton van, a kapcsolat egy időre megszakad.") }
        if !draft.enabled { t += tr("\n\nKikapcsolás után ezen a sávon senki nem tud csatlakozni, amíg vissza nem kapcsolod.") }
        return t
    }

    private func save() async {
        saving = true; error = nil
        defer { saving = false }
        do {
            let wait = try await scanner.applyWifi(draft)
            done = wait > 0
                ? tr("Elmentve. A radarészlelés miatt a WiFi kb. \(wait) másodperc múlva indul el.")
                : tr("Elmentve. A WiFi újraindul, az eszközök kb. fél percen belül visszacsatlakoznak.")
        } catch {
            self.error = error.localizedDescription
        }
    }
}
