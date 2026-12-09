import Foundation
import SwiftUI

// MARK: - Saját hálózati eszközök (switch, AP, repeater)

enum InfraKind: String, Codable, CaseIterable, Identifiable {
    case networkSwitch, accessPoint, repeater, mesh
    var id: String { rawValue }

    var label: String {
        switch self {
        case .networkSwitch: return tr("Switch")
        case .accessPoint: return tr("Access point")
        case .repeater: return tr("Repeater")
        case .mesh: return tr("Mesh egység")
        }
    }

    var symbol: String {
        switch self {
        case .networkSwitch: return "switch.2"
        case .accessPoint, .repeater, .mesh: return "wifi"
        }
    }

    var color: Color {
        switch self {
        case .networkSwitch: return Theme.blue
        case .accessPoint, .repeater, .mesh: return Theme.orange
        }
    }
}

struct InfraNode: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var kind: InfraKind
    /// Melyik csomóponthoz kapcsolódik (nil = a router).
    var parentID: UUID?
    /// Ha a csomópont maga is egy felderített eszköz (pl. egy repeater saját IP-vel), annak MAC-je.
    var linkedMAC: String?
    var note: String = ""
}

/// A felhasználó által rajzolt topológia: saját csomópontok + melyik eszköz hova tartozik.
@MainActor
final class TopologyStore: ObservableObject {
    @Published private(set) var nodes: [InfraNode] = []
    /// eszköz MAC (vagy IP, ha nincs MAC) → csomópont
    @Published private(set) var assignments: [String: UUID] = [:]

    private let nodesKey = "topology.nodes.v1"
    private let assignKey = "topology.assignments.v1"

    init() { load() }

    func node(_ id: UUID?) -> InfraNode? { nodes.first { $0.id == id } }

    func parent(of device: NetworkDevice) -> UUID? {
        guard let id = assignments[device.id], nodes.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Csomópontok fa-sorrendben (szülő előbb, mint a gyerek), mélységgel.
    var ordered: [(node: InfraNode, depth: Int)] {
        var out: [(InfraNode, Int)] = []
        func walk(_ parent: UUID?, _ depth: Int) {
            for n in nodes.filter({ $0.parentID == parent }).sorted(by: { $0.name < $1.name }) {
                out.append((n, depth))
                walk(n.id, depth + 1)
            }
        }
        walk(nil, 1)
        // árva (pl. törölt szülő) csomópontok
        for n in nodes where !out.contains(where: { $0.0.id == n.id }) { out.append((n, 1)) }
        return out
    }

    /// Az adott csomópont és minden leszármazottja (körkörös hivatkozás elkerülésére).
    func descendants(of id: UUID) -> Set<UUID> {
        var set: Set<UUID> = [id]
        var changed = true
        while changed {
            changed = false
            for n in nodes where n.parentID.map(set.contains) == true && !set.contains(n.id) {
                set.insert(n.id)
                changed = true
            }
        }
        return set
    }

    func save(_ node: InfraNode) {
        var n = node
        if let p = n.parentID, descendants(of: n.id).contains(p) { n.parentID = nil }
        if let i = nodes.firstIndex(where: { $0.id == n.id }) { nodes[i] = n } else { nodes.append(n) }
        if let mac = n.linkedMAC { assignments[mac] = nil }
        persist()
    }

    func delete(_ node: InfraNode) {
        for i in nodes.indices where nodes[i].parentID == node.id { nodes[i].parentID = node.parentID }
        for (k, v) in assignments where v == node.id { assignments[k] = node.parentID }
        nodes.removeAll { $0.id == node.id }
        persist()
    }

    func assign(_ deviceID: String, to nodeID: UUID?) {
        if nodes.contains(where: { $0.linkedMAC == deviceID && $0.id == nodeID }) { return }
        assignments[deviceID] = nodeID
        persist()
    }

    func linkedNode(for device: NetworkDevice) -> InfraNode? {
        nodes.first { $0.linkedMAC != nil && $0.linkedMAC == device.id }
    }

    private func load() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: nodesKey), let v = try? JSONDecoder().decode([InfraNode].self, from: data) { nodes = v }
        if let data = d.data(forKey: assignKey), let v = try? JSONDecoder().decode([String: UUID].self, from: data) { assignments = v }
    }

    private func persist() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(nodes), forKey: nodesKey)
        d.set(try? JSONEncoder().encode(assignments), forKey: assignKey)
    }
}
