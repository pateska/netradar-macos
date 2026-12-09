import SwiftUI


// MARK: - SMS (a router SIM-kártyáján) és adatkeret

struct SMSMessage: Identifiable, Hashable {
    var id: String
    var phone: String
    var content: String
    var date: String
    var state: Int           // bit 1 = olvasott, bit 2 = vázlat
    var isRead: Bool { state & 1 != 0 }
    var isDraft: Bool { state & 2 != 0 }
}

struct DataPlan: Equatable {
    var monitorOn: Bool
    var planType: Int          // 0 = napijegy, 1 = havi keretes, 2 = havi korlátlan
    var beginDay: Int
    var overUseAction: Int     // 0 = csak emlékeztet, 1 = emlékeztet és letiltja a mobiladatot
    var totalGB: Double
    var limitGB: Double
    var usedGB: Double
    var phone: String

    var typeLabel: String {
        switch planType {
        case 0: return tr("Napijegy")
        case 1: return tr("Havi keretes")
        case 2: return tr("Havi korlátlan")
        default: return tr("Ismeretlen")
        }
    }
    var hasLimit: Bool { planType != 2 && limitGB > 0 }
    var fraction: Double { hasLimit ? min(usedGB / limitGB, 1.5) : 0 }

    /// A következő fordulónap (havi csomagnál).
    var nextReset: Date? {
        guard planType == 1, (1...31).contains(beginDay) else { return nil }
        let cal = Calendar.current, now = Date()
        var c = cal.dateComponents([.year, .month], from: now)
        c.day = min(beginDay, 28)
        guard let thisMonth = cal.date(from: c) else { return nil }
        return thisMonth > now ? thisMonth : cal.date(byAdding: .month, value: 1, to: thisMonth)
    }
}

enum SMSLimits {
    static let maxChars = 335
    static let boxSize = 100
    static func length(_ s: String) -> Int { s.utf16.count }
}

extension ScanEngine {
    private static func s(_ v: Any?) -> String {
        if let x = v as? String {
            return x.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }
                .map(String.init).joined().trimmingCharacters(in: .whitespaces)
        }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// SMS-lista és adatkeret (olvasás). A lista lekérése nem jelöli olvasottnak az üzeneteket.
    func refreshSMSAndPlan() async {
        guard let r = try? await loggedInRouter() else { return }
        if let j = await r.tryGet("xqmobile/refresh_msgbox", timeout: 30) {
            smsList = (j["msgbox"] as? [[String: Any]] ?? []).map { e in
                SMSMessage(id: Self.s(e["msg_id"]), phone: Self.s(e["contact_phone"]), content: Self.s(e["content"]),
                           date: Self.s(e["date"]), state: Int(Self.s(e["state"])) ?? 0)
            }
        }
        if let j = await r.tryGet("xqmobile/get_msgbox_count") { smsBoxCount = Int(Self.s(j["count"])) }
        let plan = await r.tryGet("xqmobile/get_data_plan_info")?["planInfo"] as? [String: Any]
        let usage = await r.tryGet("xqmobile/get_data_usage_info")?["dataUsageInfo"] as? [String: Any]
        if let plan {
            dataPlan = DataPlan(
                monitorOn: Self.s(plan["state"]) == "1",
                planType: Int(Self.s(plan["planType"])) ?? 2,
                beginDay: Int(Self.s(plan["planBeginDay"])) ?? 1,
                overUseAction: Int(Self.s(plan["dataOverUse"])) ?? 0,
                totalGB: Double(Self.s(plan["dataTotal"])) ?? 0,
                limitGB: Double(Self.s(plan["dataLimit"])) ?? 0,
                usedGB: Double(Self.s(usage?["dataCurUsage"])) ?? 0,
                phone: Self.s(plan["phone"]))
        }
        smsFetched = Date()
    }

    /// Egy beszélgetés üzenetei.
    func smsConversation(_ m: SMSMessage) async throws -> [SMSMessage] {
        let r = try await loggedInRouter()
        let j = try await r.action("xqmobile/get_dialog_msg", query: [("phoneNum", m.phone), ("msg_id", m.id)])
        return (j["msgdialoglist"] as? [[String: Any]] ?? []).map { e in
            SMSMessage(id: Self.s(e["msg_id"]), phone: Self.s(e["contact_phone"]), content: Self.s(e["content"]),
                       date: Self.s(e["date"]), state: Int(Self.s(e["state"])) ?? 0)
        }
    }

    func markSMSRead(_ m: SMSMessage) async {
        guard !m.isRead, let r = try? await loggedInRouter() else { return }
        _ = try? await r.action("xqmobile/set_msg_state_read", query: [("msg_id", m.id)])
        if let i = smsList.firstIndex(where: { $0.id == m.id }) { smsList[i].state |= 1 }
    }

    func sendSMS(to phone: String, text: String) async throws {
        let r = try await loggedInRouter()
        _ = try await r.post("xqmobile/send_msg", form: [("contact_phone", phone), ("msgtext", text)])
        await refreshSMSAndPlan()
    }

    func deleteSMS(_ m: SMSMessage) async throws {
        let r = try await loggedInRouter()
        _ = try await r.action("xqmobile/delete_msg", query: [("msgid", m.id)])
        await refreshSMSAndPlan()
    }

    func deleteSMSConversation(_ phone: String) async throws {
        let r = try await loggedInRouter()
        _ = try await r.post("xqmobile/delete_msg_dialog", form: [("phoneList", phone)])
        await refreshSMSAndPlan()
    }

    func setDataUsage(_ gb: Double) async throws {
        let r = try await loggedInRouter()
        _ = try await r.action("xqmobile/set_cur_data_usage", query: [("curDataUsage", String(format: "%.3f", gb))])
        await refreshSMSAndPlan()
    }

    func setDataPlan(_ p: DataPlan) async throws {
        let r = try await loggedInRouter()
        _ = try await r.post("xqmobile/set_data_monitor", form: [
            ("state", p.monitorOn ? "1" : "0"), ("planType", String(p.planType)), ("planBeginDay", String(p.beginDay)),
            ("planDataOverUse", String(p.overUseAction)), ("planDataTotal", Self.num(p.totalGB)),
            ("planDataLimit", Self.num(p.limitGB)), ("phone", p.phone)])
        await refreshSMSAndPlan()
    }

    private static func num(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%.2f", d)
    }
}

// MARK: - Adatkeret kártya (oldalsáv)

struct DataPlanCard: View {
    @EnvironmentObject var scanner: ScanEngine
    let plan: DataPlan
    @State private var showSMS = false
    @State private var editing = false

    var body: some View {
        Card(title: tr("ADATKERET · SMS")) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: plan.usedGB >= 100 ? "%.0f" : "%.1f", plan.usedGB))
                    .font(.system(size: 26, weight: .bold)).monospacedDigit()
                Text("GB").foregroundStyle(Theme.dim)
                Spacer()
                Text(plan.hasLimit ? "/ \(Int(plan.limitGB)) GB" : plan.typeLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(plan.hasLimit ? Theme.dim : Theme.green)
            }
            if plan.hasLimit {
                ProgressView(value: min(plan.fraction, 1))
                    .tint(plan.fraction >= 1 ? .red : plan.fraction > 0.8 ? Theme.orange : Theme.green)
            }
            VStack(spacing: 4) {
                row(tr("Csomag"), plan.typeLabel)
                if let next = plan.nextReset {
                    row(tr("Forduló"), tr("\(next.formatted(.dateTime.month(.abbreviated).day())) (\(Calendar.current.dateComponents([.day], from: Date(), to: next).day ?? 0) nap)"))
                }
                row(tr("Figyelés"), plan.monitorOn ? (plan.overUseAction == 1 && plan.hasLimit ? tr("be · keret után letilt") : tr("be")) : tr("ki"))
            }
            HStack {
                Button { showSMS = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "message.fill")
                        Text("SMS")
                        if unread > 0 {
                            Text("\(unread)").font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.red, in: Capsule()).foregroundStyle(.white)
                        }
                    }
                }
                .controlSize(.small)
                Spacer()
                Button(tr("Beállítás…")) { editing = true }.controlSize(.small)
            }
        }
        .sheet(isPresented: $showSMS) { SMSWindow().environmentObject(scanner) }
        .sheet(isPresented: $editing) { DataPlanEditor(plan: plan).environmentObject(scanner) }
    }

    private var unread: Int { scanner.smsList.filter { !$0.isRead && !$0.isDraft }.count }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Theme.dim)
            Spacer()
            Text(v).monospacedDigit()
        }
        .font(.system(size: 11.5))
    }
}

// MARK: - SMS ablak

struct SMSWindow: View {
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SMSMessage?
    @State private var conversation: [SMSMessage] = []
    @State private var loadingConv = false
    @State private var composing = false
    @State private var newPhone = ""
    @State private var text = ""
    @State private var pending: PendingChange?
    @State private var status: AdminStatus?
    @State private var refreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "message.fill").foregroundStyle(Theme.cyan)
                Text(tr("SMS a router SIM-kártyáján")).font(.system(size: 17, weight: .bold))
                if let c = scanner.smsBoxCount {
                    Text("\(c)/\(SMSLimits.boxSize)").font(.system(size: 11)).monospacedDigit()
                        .foregroundStyle(c >= SMSLimits.boxSize - 5 ? Theme.orange : Theme.dim)
                        .help(tr("A SIM-en tárolt üzenetek száma. Ha megtelik, nem érkezik új üzenet."))
                }
                Spacer()
                Button { Task { refreshing = true; await scanner.refreshSMSAndPlan(); refreshing = false } } label: {
                    Image(systemName: "arrow.clockwise")
                }.buttonStyle(.borderless).disabled(refreshing)
                Button { selected = nil; composing = true; newPhone = ""; text = "" } label: {
                    Label(tr("Új üzenet"), systemImage: "square.and.pencil")
                }
                Button(tr("Kész")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch status {
            case .working: HStack { ProgressView().controlSize(.small); Text(tr("Folyamatban…")).font(.system(size: 12)) }
            case .ok(let m): Label(m, systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.green)
            case .error(let m): Label(m, systemImage: "xmark.octagon.fill").font(.system(size: 12)).foregroundStyle(.red)
            case nil: EmptyView()
            }

            HStack(spacing: 0) {
                list.frame(width: 260)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(22)
        .frame(width: 780, height: 560)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .modifier(ChangeRunner(pending: $pending, status: $status))
        .task { await scanner.refreshSMSAndPlan() }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if scanner.smsList.isEmpty {
                    Text(tr("Nincs üzenet.")).foregroundStyle(Theme.dim).padding(.top, 40)
                }
                ForEach(scanner.smsList) { m in
                    Button { open(m) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(m.isRead || m.isDraft ? .clear : Theme.cyan).frame(width: 7, height: 7).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(m.phone).font(.system(size: 12.5, weight: m.isRead ? .regular : .bold)).lineLimit(1)
                                    Spacer()
                                    Text(m.date).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1)
                                }
                                Text((m.isDraft ? tr("Vázlat: ") : "") + m.content)
                                    .font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(2)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected?.phone == m.phone ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
    }

    @ViewBuilder private var detail: some View {
        if composing {
            VStack(alignment: .leading, spacing: 10) {
                Text(tr("Új üzenet")).font(.system(size: 14, weight: .semibold))
                TextField(tr("Telefonszám (pl. +36301234567)"), text: $newPhone).textFieldStyle(.roundedBorder).monospaced()
                composer(to: newPhone.trimmingCharacters(in: .whitespaces))
                Spacer()
            }
            .padding(14)
        } else if let sel = selected {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(sel.phone).font(.system(size: 14, weight: .semibold)).textSelection(.enabled)
                    Spacer()
                    Button(role: .destructive) { pending = deleteConversation(sel.phone) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help(tr("A teljes beszélgetés törlése"))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if loadingConv { ProgressView().frame(maxWidth: .infinity) }
                        ForEach(conversation) { m in bubble(m) }
                    }
                }
                if sel.phone.contains(where: \.isNumber) && !sel.phone.contains(where: \.isLetter) {
                    composer(to: sel.phone)
                } else {
                    Text(tr("Erre a feladóra nem lehet válaszolni (szolgáltatói/névvel érkező üzenet)."))
                        .font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
            }
            .padding(14)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 28)).foregroundStyle(Theme.dim)
                Text(tr("Válassz egy beszélgetést")).foregroundStyle(Theme.dim)
            }
        }
    }

    private func bubble(_ m: SMSMessage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(m.content).font(.system(size: 12.5)).textSelection(.enabled)
            HStack {
                Text((m.isDraft ? tr("Vázlat · ") : "") + m.date).font(.system(size: 10)).foregroundStyle(Theme.dim)
                Spacer()
                Button { pending = deleteOne(m) } label: { Image(systemName: "trash").font(.system(size: 10)) }
                    .buttonStyle(.borderless).foregroundStyle(Theme.dim)
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private func composer(to phone: String) -> some View {
        let len = SMSLimits.length(text)
        let tooLong = len > SMSLimits.maxChars
        let validPhone = phone.range(of: #"^\+?[0-9]{3,20}$"#, options: .regularExpression) != nil
        return VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: $text)
                .font(.system(size: 12.5))
                .frame(height: 70)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("\(len)/\(SMSLimits.maxChars)").font(.system(size: 10.5)).monospacedDigit()
                    .foregroundStyle(tooLong ? .red : Theme.dim)
                Text(tr("· SMS-díj a SIM tarifája szerint")).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                Spacer()
                Button(tr("Küldés…")) {
                    let body = text
                    pending = PendingChange(title: tr("Elküldöd az SMS-t?"),
                        message: tr("Címzett: \(phone)\n\n\(body)\n\nA router SIM-kártyájáról megy el; a díját a mobilszolgáltató a SIM tarifája szerint számolja."),
                        button: tr("Küldés"), done: tr("Elküldve.")) { [scanner] in
                            try await scanner.sendSMS(to: phone, text: body)
                            await MainActor.run { text = ""; composing = false }
                        }
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tooLong || !validPhone)
            }
        }
    }

    private func open(_ m: SMSMessage) {
        composing = false
        selected = m
        conversation = []
        loadingConv = true
        Task {
            defer { loadingConv = false }
            do {
                conversation = try await scanner.smsConversation(m)
                if conversation.isEmpty { conversation = [m] }
            } catch {
                conversation = [m]
            }
            await scanner.markSMSRead(m)
        }
    }

    private func deleteOne(_ m: SMSMessage) -> PendingChange {
        PendingChange(title: tr("Törlöd az üzenetet?"), message: tr("\(m.phone), \(m.date)\n\nA törlés végleges, nem vonható vissza."),
                      button: tr("Törlés"), destructive: true, done: tr("Törölve.")) { [scanner] in
            try await scanner.deleteSMS(m)
            await MainActor.run {
                conversation.removeAll { $0.id == m.id }
                if conversation.isEmpty { selected = nil }
            }
        }
    }

    private func deleteConversation(_ phone: String) -> PendingChange {
        let n = scanner.smsList.filter { $0.phone == phone }.count
        return PendingChange(title: tr("Törlöd a teljes beszélgetést?"),
            message: tr("\(phone) összes üzenete törlődik a SIM-ről\(n > 1 ? tr(" (\(n) db)") : ""). A törlés végleges."),
            button: tr("Beszélgetés törlése"), destructive: true, done: tr("Törölve.")) { [scanner] in
            try await scanner.deleteSMSConversation(phone)
            await MainActor.run { selected = nil; conversation = [] }
        }
    }
}

// MARK: - Adatkeret beállítás

struct DataPlanEditor: View {
    @EnvironmentObject var scanner: ScanEngine
    @Environment(\.dismiss) private var dismiss
    let original: DataPlan
    @State private var draft: DataPlan
    @State private var usedText: String
    @State private var pending: PendingChange?
    @State private var status: AdminStatus?

    init(plan: DataPlan) {
        original = plan
        _draft = State(initialValue: plan)
        _usedText = State(initialValue: String(format: "%.2f", plan.usedGB))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Adatkeret figyelése")).font(.system(size: 16, weight: .bold))
            Text(tr("A router számolja a mobilnetes forgalmat. Itt a csomagodhoz igazíthatod, és beállíthatod, mi történjen a keret elérésekor."))
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
            Form {
                Toggle(tr("Figyelés bekapcsolva"), isOn: $draft.monitorOn)
                Picker(tr("Csomag"), selection: $draft.planType) {
                    Text(tr("Havi korlátlan")).tag(2); Text(tr("Havi keretes")).tag(1); Text(tr("Napijegy")).tag(0)
                }
                if draft.planType == 1 {
                    Picker(tr("Fordulónap"), selection: $draft.beginDay) {
                        ForEach(1...31, id: \.self) { Text(tr("minden hónap \($0).")).tag($0) }
                    }
                }
                if draft.planType != 2 {
                    TextField(tr("Teljes keret (GB)"), value: $draft.totalGB, format: .number)
                    TextField(tr("Figyelmeztetés ennél (GB)"), value: $draft.limitGB, format: .number)
                    Picker(tr("A keret elérésekor"), selection: $draft.overUseAction) {
                        Text(tr("Csak emlékeztessen")).tag(0)
                        Text(tr("Emlékeztessen és tiltsa le a mobilnetet")).tag(1)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(status == .working)

            if draft.planType != 2 && draft.overUseAction == 1 && draft.monitorOn {
                Label(tr("Ha a keret betelik, a router lekapcsolja a mobilnetet: az egész lakásban megszűnik az internet, amíg vissza nem kapcsolod vagy le nem jár a hónap."),
                      systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.orange)
            }

            GroupBox {
                HStack {
                    Text(tr("Eddigi használat ebben a ciklusban"))
                    Spacer()
                    TextField("", text: $usedText).frame(width: 80).multilineTextAlignment(.trailing).monospacedDigit()
                        .textFieldStyle(.roundedBorder)
                    Text("GB").foregroundStyle(Theme.dim)
                    Button(tr("Javítás…")) {
                        guard let gb = Double(usedText.replacingOccurrences(of: ",", with: ".")), (0...10000).contains(gb) else {
                            status = .error(tr("0 és 10000 GB közötti számot adj meg.")); return
                        }
                        pending = PendingChange(title: tr("Átírod a számlálót?"),
                            message: tr("A router eddigi használat-számlálója \(String(format: "%.2f", original.usedGB)) GB helyett \(String(format: "%.2f", gb)) GB lesz. Ez csak a router számlálója, a szolgáltató mérését nem változtatja."),
                            button: tr("Átírás")) { [scanner] in try await scanner.setDataUsage(gb) }
                    }
                    .disabled(Double(usedText.replacingOccurrences(of: ",", with: ".")) == original.usedGB)
                }
                Text(tr("Ha a szolgáltató appja mást mutat, itt egyeztetheted.")).font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            switch status {
            case .working: HStack { ProgressView().controlSize(.small); Text(tr("Mentés…")).font(.system(size: 12)) }
            case .ok(let m): Label(m, systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.green)
            case .error(let m): Label(m, systemImage: "xmark.octagon.fill").font(.system(size: 12)).foregroundStyle(.red)
            case nil: EmptyView()
            }

            HStack {
                Spacer()
                Button(tr("Bezárás")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Mentés…")) {
                    let d = draft
                    pending = PendingChange(title: tr("Menti a router az adatkeret beállítását?"), message: summary(d),
                                            button: tr("Mentés"), destructive: d.overUseAction == 1 && d.planType != 2 && d.monitorOn) { [scanner] in
                        try await scanner.setDataPlan(d)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft == original || (draft.planType != 2 && draft.limitGB <= 0))
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .modifier(ChangeRunner(pending: $pending, status: $status))
    }

    private func summary(_ d: DataPlan) -> String {
        var s = tr("Figyelés: \(d.monitorOn ? tr("be") : tr("ki"))\nCsomag: \(d.typeLabel)")
        if d.planType == 1 { s += tr("\nFordulónap: minden hónap \(d.beginDay).") }
        if d.planType != 2 {
            s += tr("\nKeret: \(Int(d.totalGB)) GB, figyelmeztetés: \(Int(d.limitGB)) GB")
            s += tr("\nKeret elérésekor: ") + (d.overUseAction == 1 ? tr("a mobilnet LETILTÁSA") : tr("csak emlékeztetés"))
        }
        return s
    }
}
