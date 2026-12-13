import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Notifier.shared.setUp()
        UpdateChecker.shared.start()
    }
    /// Menüsor-ikonnal az app ablak nélkül is fut tovább.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !AppSettings.menuBarEnabled }
}

struct NetRadarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var scanner = ScanEngine()
    @StateObject private var traffic = TrafficMonitor()
    @StateObject private var topology = TopologyStore()
    @StateObject private var history = NetHistory.shared
    @StateObject private var updates = UpdateChecker.shared
    @AppStorage(AppSettings.menuBarKey) private var menuBar = true

    init() { AppSettings.register() }

    var body: some Scene {
        WindowGroup(tr("NetRadar"), id: "main") {
            ContentView()
                .environmentObject(scanner)
                .environmentObject(traffic)
                .environmentObject(topology)
                .environmentObject(history)
                .environmentObject(updates)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1100, minHeight: 700)
                .onAppear {
                    history.start()
                    MCPServer.shared.scanner = scanner
                    MCPServer.shared.traffic = traffic
                    MCPServer.shared.apply()
                    WifiAnalyzer.shared.startBackground(scanner: scanner)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1400, height: 860)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(tr("Frissítés keresése…")) { Task { await updates.check() } }
            }
            CommandGroup(after: .newItem) {
                Button(tr("Szkennelés most")) { Task { await scanner.scan() } }
                    .keyboardShortcut("r")
                if WindowSnapshot.enabled {
                    Button("Save window images") { WindowSnapshot.saveAll() }
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                }
            }
        }

        Window(tr("Előzmények"), id: "history") {
            HistoryView()
                .environmentObject(scanner)
                .environmentObject(history)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1040, height: 820)

        Window(tr("Helykereső"), id: "vario") {
            VarioView()
                .environmentObject(scanner)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 600, height: 760)

        MenuBarExtra(isInserted: $menuBar) {
            MenuBarContent()
                .environmentObject(scanner)
                .environmentObject(traffic)
                .environmentObject(updates)
                .preferredColorScheme(.dark)
        } label: {
            MenuBarLabel(scanner: scanner, traffic: traffic)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Színek

enum Theme {
    static let bg = Color(red: 0.035, green: 0.047, blue: 0.067)
    static let card = Color.white.opacity(0.045)
    static let stroke = Color.white.opacity(0.10)
    static let green = Color(red: 0.30, green: 0.92, blue: 0.55)
    static let blue = Color(red: 0.25, green: 0.62, blue: 1.0)
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.22)
    static let cyan = Color(red: 0.35, green: 0.82, blue: 1.0)
    static let dim = Color.white.opacity(0.55)

    static func latency(_ ms: Double?) -> Color {
        guard let ms else { return .gray }
        if ms < 15 { return green }
        if ms < 80 { return .yellow }
        return orange
    }

    static func accent(_ d: NetworkDevice) -> Color {
        if !d.isOnline { return .gray }
        if d.isSelf { return blue }
        if d.isGateway { return green }
        return d.resolvedName == nil && d.customName == nil ? orange : green
    }
}
