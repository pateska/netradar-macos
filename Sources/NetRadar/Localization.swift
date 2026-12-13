import SwiftUI
import AppKit

// MARK: - Nyelv / Language
//
// A forráskód szövegei magyarul vannak; ezek egyben a fordítási kulcsok is.
// tr("Szöveg \(x) itt") → kulcs: "Szöveg %@ itt"; angolul a Strings_en.swift táblából jön a fordítás,
// ahol az értékek sorrendje %1$@, %2$@ … formában átrendezhető.

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, hu, en
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return tr("Rendszer szerint")
        case .hu: return "Magyar"
        case .en: return "English"
        }
    }

    static let defaultsKey = "appLanguage"

    static var preference: AppLanguage {
        get { AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            // a rendszer saját szövegei (pl. „Mégse” gombok) is ezt a nyelvet kövessék
            if newValue == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
            else { UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages") }
        }
    }

    /// Új nyelv csak újraindítás után érvényes: az app bezárja és újranyitja magát.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    /// Az indításkor érvényes nyelv (váltás után az app újraindítását kérjük).
    static let current: AppLanguage = {
        switch preference {
        case .hu: return .hu
        case .en: return .en
        case .system:
            return (Locale.preferredLanguages.first ?? "en").hasPrefix("hu") ? .hu : .en
        }
    }()
}

struct LocString: ExpressibleByStringInterpolation {
    var key = ""
    var args: [String] = []

    init(stringLiteral value: String) { key = value.replacingOccurrences(of: "%", with: "%%") }

    init(stringInterpolation: Interpolation) { key = stringInterpolation.key; args = stringInterpolation.args }

    struct Interpolation: StringInterpolationProtocol {
        var key = ""
        var args: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ s: String) { key += s.replacingOccurrences(of: "%", with: "%%") }
        mutating func appendInterpolation<T>(_ v: T) { key += "%@"; args.append("\(v)") }
        mutating func appendInterpolation(_ v: Double, specifier: String) { key += "%@"; args.append(String(format: specifier, v)) }
        mutating func appendInterpolation(_ v: Int, specifier: String) { key += "%@"; args.append(String(format: specifier, v)) }
    }
}

/// Fordítás: magyarul az eredeti szöveg, angolul a táblából (ha hiányzik, marad a magyar).
func tr(_ s: LocString) -> String {
    let template = AppLanguage.current == .en ? (englishStrings[s.key] ?? s.key) : s.key
    return fill(template, s.args)
}

/// Futás közben összerakott kulcsra (pl. enum nyers értéke).
func trKey(_ key: String) -> String {
    AppLanguage.current == .en ? (englishStrings[key] ?? key) : key
}

private func fill(_ template: String, _ args: [String]) -> String {
    var out = ""
    var next = 0
    var last = ""                       // a legutóbb beírt érték (az angol többes számhoz)
    var i = template.startIndex
    while i < template.endIndex {
        let c = template[i]
        // "{s}": angol többes szám jele – 1 után elmarad, minden más szám után "s"
        if c == "{", template[i...].hasPrefix("{s}") {
            if last != "1" { out += "s" }
            i = template.index(i, offsetBy: 3)
            continue
        }
        guard c == "%" else { out.append(c); i = template.index(after: i); continue }
        let j = template.index(after: i)
        guard j < template.endIndex else { out.append(c); break }
        if template[j] == "%" { out.append("%"); i = template.index(after: j); continue }
        if template[j] == "@" {
            last = next < args.count ? args[next] : ""
            out += last
            next += 1
            i = template.index(after: j)
            continue
        }
        // pozicionális: %2$@
        var k = j
        var num = ""
        while k < template.endIndex, template[k].isNumber { num.append(template[k]); k = template.index(after: k) }
        if !num.isEmpty, k < template.endIndex, template[k] == "$" {
            let at = template.index(after: k)
            if at < template.endIndex, template[at] == "@", let n = Int(num), n >= 1 {
                last = n - 1 < args.count ? args[n - 1] : ""
                out += last
                i = template.index(after: at)
                continue
            }
        }
        out.append(c)
        i = j
    }
    return out
}

// MARK: - Nyelvválasztó

struct LanguagePicker: View {
    @State private var choice = AppLanguage.preference
    @State private var askRestart = false

    var body: some View {
        Picker("Nyelv / Language", selection: $choice) {
            ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
        }
        .onChange(of: choice) { _, new in
            guard new != AppLanguage.preference else { return }
            AppLanguage.preference = new
            askRestart = true
        }
        .alert(AppLanguage.current == .en ? "Restart NetRadar to change the language?" : "Újraindítod a NetRadart a nyelvváltáshoz?",
               isPresented: $askRestart) {
            Button(AppLanguage.current == .en ? "Restart now" : "Újraindítás most") { AppLanguage.relaunch() }
            Button(AppLanguage.current == .en ? "Later" : "Később", role: .cancel) {}
        }
    }
}
