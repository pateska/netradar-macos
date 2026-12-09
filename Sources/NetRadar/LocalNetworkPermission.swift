import Foundation
import Network

/// macOS csak akkor mutatja meg az ARP-táblát (MAC-címeket) és engedi a helyi névfeloldást,
/// ha az app megkapta a "Helyi hálózat" engedélyt. Egy apró UDP csomag kiváltja a rendszer kérdését.
enum LocalNetworkPermission {
    private static var connection: NWConnection?

    static func trigger(host: String? = nil) {
        let target = host ?? "224.0.0.251"
        let c = NWConnection(host: NWEndpoint.Host(target), port: 9, using: .udp)
        connection?.cancel()
        connection = c
        c.stateUpdateHandler = { state in
            if case .ready = state {
                c.send(content: Data([0]), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        c.start(queue: .global(qos: .utility))
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspaceOpener.open(url)
        }
    }
}

import AppKit
enum NSWorkspaceOpener { static func open(_ url: URL) { NSWorkspace.shared.open(url) } }
