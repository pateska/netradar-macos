import Foundation
import Network
import SwiftUI
import AppKit

// MARK: - MCP szerver (Model Context Protocol)
//
// Csak olvasható hozzáférés a NetRadar adataihoz AI-asszisztensek (pl. Claude) számára.
// - Streamable HTTP: POST http://127.0.0.1:47615/mcp, JSON-RPC 2.0, egyszerű JSON válaszokkal.
// - Csak a saját gépről érhető el (127.0.0.1), és minden kéréshez kell a Bearer token.
// - Routert módosító művelet NINCS benne. Jelszót, WiFi-jelszót, router-tokent soha nem ad ki;
//   az SMS-ek tartalma csak külön engedéllyel (Beállítások) látszik.
// - Claude Desktophoz: a NetRadar bináris `--mcp` kapcsolóval stdio↔HTTP hídként fut (lásd MCPBridge).

enum MCPConfig {
    static let port: UInt16 = 47615
    static let enabledKey = "mcpServerEnabled"
    static let tokenKey = "mcpToken"
    static let smsKey = "mcpShareSMS"
    static let bundleID = "local.netradar.app"

    static var url: String { "http://127.0.0.1:\(port)/mcp" }

    /// A token első használatkor jön létre (32 véletlen bájt, hex).
    static var token: String {
        if let t = UserDefaults.standard.string(forKey: tokenKey), t.count >= 32 { return t }
        return regenerateToken()
    }

    @discardableResult static func regenerateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(t, forKey: tokenKey)
        return t
    }

    static var executablePath: String { Bundle.main.executablePath ?? "/Applications/NetRadar.app/Contents/MacOS/NetRadar" }

    static var claudeCodeCommand: String {
        "claude mcp add --transport http --scope user netradar \(url) --header \"Authorization: Bearer \(token)\""
    }

    static var desktopConfig: String {
        """
        "netradar": {
          "command": "\(executablePath)",
          "args": ["--mcp"]
        }
        """
    }
}

// MARK: - HTTP réteg

@MainActor
final class MCPServer: ObservableObject {
    static let shared = MCPServer()

    @Published private(set) var running = false
    @Published private(set) var lastError: String?
    @Published private(set) var requestCount = 0
    @Published private(set) var lastClient: String?

    weak var scanner: ScanEngine?
    weak var traffic: TrafficMonitor?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "netradar.mcp")

    func apply() {
        UserDefaults.standard.bool(forKey: MCPConfig.enabledKey) ? start() : stop()
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: MCPConfig.port)!)
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in self?.accept(conn) }
            }
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: self?.running = true; self?.lastError = nil
                    case .failed(let e):
                        self?.running = false
                        self?.lastError = tr("Nem indult el: \(e.localizedDescription)")
                        self?.listener?.cancel(); self?.listener = nil
                    case .cancelled: self?.running = false
                    default: break
                    }
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            lastError = tr("Nem indult el: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        running = false
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private nonisolated func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 4 << 20 { Self.send(conn, status: 413, body: Data()); return }
            if let req = HTTPRequest.parse(buf) {
                Task { @MainActor in await self.handle(req, conn) }
            } else if done || error != nil {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private func handle(_ req: HTTPRequest, _ conn: NWConnection) async {
        // DNS-rebinding és idegen weboldalak ellen: csak helyi Host / Origin.
        let host = (req.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard ["127.0.0.1", "localhost"].contains(host) else { return Self.send(conn, status: 403, json: ["error": "forbidden host"]) }
        if let origin = req.headers["origin"], !(origin.hasPrefix("http://127.0.0.1") || origin.hasPrefix("http://localhost")) {
            return Self.send(conn, status: 403, json: ["error": "forbidden origin"])
        }
        guard req.path == "/mcp" || req.path.hasPrefix("/mcp?") else { return Self.send(conn, status: 404, json: ["error": "not found"]) }
        guard Self.constantTimeEqual(req.headers["authorization"] ?? "", "Bearer \(MCPConfig.token)") else {
            return Self.send(conn, status: 401, json: ["error": "missing or invalid bearer token"],
                             extra: ["WWW-Authenticate": "Bearer"])
        }
        switch req.method {
        case "POST": break
        case "DELETE": return Self.send(conn, status: 200, body: Data())
        default: return Self.send(conn, status: 405, json: ["error": "use POST"], extra: ["Allow": "POST, DELETE"])
        }
        guard let msg = try? JSONSerialization.jsonObject(with: req.body) else {
            return Self.send(conn, status: 400, json: Self.rpcError(nil, -32700, "Parse error"))
        }
        requestCount += 1
        if let batch = msg as? [[String: Any]] {
            var out: [[String: Any]] = []
            for m in batch { if let r = await dispatch(m) { out.append(r) } }
            return out.isEmpty ? Self.send(conn, status: 202, body: Data()) : Self.send(conn, status: 200, json: out)
        }
        guard let m = msg as? [String: Any] else {
            return Self.send(conn, status: 400, json: Self.rpcError(nil, -32600, "Invalid Request"))
        }
        if let r = await dispatch(m) {
            Self.send(conn, status: 200, json: r, extra: ["Mcp-Session-Id": "netradar"])
        } else {
            Self.send(conn, status: 202, body: Data())
        }
    }

    /// Egy JSON-RPC üzenet. Értesítésre (nincs id) nil.
    private func dispatch(_ m: [String: Any]) async -> [String: Any]? {
        let id = m["id"]
        let method = m["method"] as? String ?? ""
        let params = m["params"] as? [String: Any] ?? [:]
        guard id != nil else { return nil }   // notifications/initialized stb.

        switch method {
        case "initialize":
            if let info = params["clientInfo"] as? [String: Any] { lastClient = info["name"] as? String }
            let v = params["protocolVersion"] as? String ?? "2025-06-18"
            return Self.rpcResult(id, [
                "protocolVersion": v,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "netradar", "title": "NetRadar", "version": UpdateChecker.currentVersion],
                "instructions": """
                NetRadar is a macOS home-network dashboard. These tools are read-only and return live data from the \
                running app: devices on the LAN, the Xiaomi/Magenta 5G router (signal, Wi-Fi, traffic, fixed IPs, \
                port forwards, UPnP, DMZ, QoS, data plan) and the internet monitor history. Speeds are in Mbit/s, \
                totals in bytes, times in ISO 8601. Router data needs the user to be signed in to the router in NetRadar.
                """,
            ])
        case "ping":
            return Self.rpcResult(id, [:])
        case "tools/list":
            return Self.rpcResult(id, ["tools": MCPTools.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            guard let scanner else { return Self.rpcResult(id, MCPTools.errorContent("NetRadar is still starting.")) }
            let tools = MCPTools(scanner: scanner, traffic: traffic, history: NetHistory.shared)
            return Self.rpcResult(id, await tools.call(name, args))
        case "resources/list":
            return Self.rpcResult(id, ["resources": []])
        case "prompts/list":
            return Self.rpcResult(id, ["prompts": []])
        default:
            return Self.rpcError(id, -32601, "Method not found: \(method)")
        }
    }

    // MARK: Segédek

    nonisolated static func rpcResult(_ id: Any?, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]
    }

    nonisolated static func rpcError(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    nonisolated static func send(_ conn: NWConnection, status: Int, json: Any, extra: [String: String] = [:]) {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes])) ?? Data()
        send(conn, status: status, body: body, contentType: "application/json", extra: extra)
    }

    nonisolated static func send(_ conn: NWConnection, status: Int, body: Data, contentType: String? = nil, extra: [String: String] = [:]) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 413: "Payload Too Large"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    nonisolated static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    /// nil, ha a kérés még nem érkezett meg teljesen.
    static func parse(_ data: Data) -> HTTPRequest? {
        guard let sep = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[data.startIndex..<sep.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let len = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = sep.upperBound
        guard data.count - (bodyStart - data.startIndex) >= len else { return nil }
        return HTTPRequest(method: String(first[0]), path: String(first[1]), headers: headers,
                           body: data[bodyStart..<(bodyStart + len)])
    }
}

// MARK: - Eszközök (tools)

@MainActor
struct MCPTools {
    let scanner: ScanEngine
    let traffic: TrafficMonitor?
    let history: NetHistory

    static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ title: String, _ desc: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
            var schema: [String: Any] = ["type": "object", "properties": props]
            if !required.isEmpty { schema["required"] = required }
            return ["name": name, "title": title, "description": desc, "inputSchema": schema,
                    "annotations": ["readOnlyHint": true, "openWorldHint": false]]
        }
        return [
            tool("get_overview", "Network overview",
                 "Snapshot of the whole home network: this Mac's interface, online/offline device counts, router connection state, internet monitor status, 5G/4G signal summary, current internet speed and data plan."),
            tool("list_devices", "List devices",
                 "All devices NetRadar knows on the LAN with name, IP, MAC, manufacturer, device type, connection (wired / 2.4 / 5 / 6 GHz / guest), latency, live router traffic and first/last seen.",
                 ["online_only": ["type": "boolean", "description": "Only devices online now (default false)."]]),
            tool("get_device", "Device details",
                 "Everything about one device. Match by IP, MAC or (part of) its name.",
                 ["query": ["type": "string", "description": "IP address, MAC address or name fragment."]], required: ["query"]),
            tool("get_mobile_signal", "5G / 4G signal",
                 "Mobile connection of the 5G router: link type, operator, RSRP/RSRQ/SINR, bands, cell IDs, carrier aggregation and every raw field the router reports."),
            tool("get_wifi", "Wi-Fi networks",
                 "The router's Wi-Fi networks (SSID, band, channel, width, encryption, Wi-Fi 6, hidden, enabled) and how many devices use each, plus LAN port link states, Xiaomi Mesh nodes and channel changes the router made on its own (e.g. radar on DFS channels). Passwords are never included."),
            tool("scan_wifi_neighbors", "Neighbour Wi-Fi and channel advice",
                 "Scans nearby Wi-Fi networks with this Mac's Wi-Fi card (takes a few seconds, changes nothing) and returns them with channel, width and signal, plus a per-band channel recommendation for the router based on interference. The scan is done from the Mac's location."),
            tool("get_router", "Router configuration",
                 "Router status (model, firmware, CPU, memory, uptime) and configuration: fixed IPs (DHCP reservations), port forwarding, UPnP mappings, DMZ and QoS limits."),
            tool("get_traffic", "Traffic",
                 "Current internet speed of the whole network (from the router) and of this Mac, totals since router start, and the top devices by current traffic.",
                 ["top": ["type": "integer", "description": "How many devices to list (default 10)."]]),
            tool("get_history", "Internet monitor history",
                 "Internet availability, outages, latency and 5G signal history for a time window, with hourly averages and cell changes.",
                 ["hours": ["type": "number", "description": "Look-back window in hours, 1–720 (default 24)."]]),
            tool("get_data_plan", "Data plan",
                 "Mobile data plan from the router: type, monthly limit, used GB, reset day and over-use action."),
            tool("list_sms", "SMS messages",
                 "SMS messages on the router's SIM card. Only works if the user allowed sharing SMS in NetRadar settings.",
                 ["limit": ["type": "integer", "description": "Newest N messages (default 20)."]]),
            tool("scan_now", "Scan now",
                 "Runs a new network scan in NetRadar (ping sweep, ARP, name lookup; read-only, changes nothing on the router) and returns the result counts."),
        ]
    }()

    func call(_ name: String, _ a: [String: Any]) async -> [String: Any] {
        switch name {
        case "get_overview": return Self.content(overview())
        case "list_devices":
            let onlyOnline = a["online_only"] as? Bool ?? false
            let list = scanner.devices.filter { !onlyOnline || $0.isOnline }
            return Self.content(["count": list.count, "devices": list.map(device)])
        case "get_device":
            let q = (a["query"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard !q.isEmpty else { return Self.errorContent("query is required") }
            let qm = q.replacingOccurrences(of: "-", with: ":")
            let hits = scanner.devices.filter {
                $0.ip == q || $0.mac.lowercased() == qm || $0.displayName.lowercased().contains(q)
                    || ($0.vendor?.lowercased().contains(q) ?? false)
            }
            if hits.isEmpty { return Self.errorContent("No device matches '\(q)'.") }
            return Self.content(["matches": hits.prefix(10).map { device($0, detailed: true) }])
        case "get_mobile_signal":
            guard let m = scanner.mobile else { return Self.errorContent(routerHint) }
            return Self.content(mobile(m, raw: true))
        case "get_wifi": return Self.content(wifi())
        case "get_router":
            // a beállításokat csak olvassuk; ha még nincs betöltve vagy régi, most lekérjük
            if case .connected = scanner.routerState,
               Date().timeIntervalSince(scanner.routerConfig?.loadedAt ?? .distantPast) > 300 {
                try? await scanner.loadRouterConfig()
            }
            return Self.content(router())
        case "get_traffic":
            let top = max(1, min(50, (a["top"] as? Int) ?? 10))
            return Self.content(trafficInfo(top: top))
        case "get_history":
            let h = max(1, min(720, (a["hours"] as? Double) ?? Double(a["hours"] as? Int ?? 24)))
            return Self.content(historyInfo(hours: h))
        case "get_data_plan":
            guard let p = scanner.dataPlan else { return Self.errorContent(routerHint) }
            return Self.content(plan(p))
        case "list_sms":
            guard UserDefaults.standard.bool(forKey: MCPConfig.smsKey) else {
                return Self.errorContent("SMS sharing is turned off. The user can allow it in NetRadar › Settings › MCP server › Share SMS messages.")
            }
            let n = max(1, min(200, (a["limit"] as? Int) ?? 20))
            return Self.content(["count": scanner.smsList.count, "messages": scanner.smsList.prefix(n).map {
                ["from": $0.phone, "date": $0.date, "text": $0.content, "read": $0.isRead, "draft": $0.isDraft] as [String: Any]
            }])
        case "scan_wifi_neighbors":
            let an = WifiAnalyzer.shared
            await an.scan(wifi: scanner.wifi)
            if let e = an.error { return Self.errorContent(e) }
            let nets: [[String: Any]] = an.neighbors.map {
                Self.clean(["ssid": $0.ssid, "band": $0.band.rawValue, "channel": $0.channel, "width_mhz": $0.width,
                            "rssi_dbm": $0.rssi, "own_network": $0.isOwn])
            }
            let adv: [[String: Any]] = an.advice.map { a in
                Self.clean([
                    "band": a.band.rawValue, "ssid": a.network.ssid, "width_mhz": a.width,
                    "current_channel": a.current, "auto_channel": a.network.autoChannel,
                    "current_interference_dbm": a.currentScore.map { Self.round($0.level) },
                    "recommended_channel": a.best?.channel, "recommended_interference_dbm": a.best.map { Self.round($0.level) },
                    "recommended_is_dfs": a.best?.dfs, "change_recommended": a.shouldChange,
                    "channels": a.scores.map { ["channel": $0.channel, "interference_dbm": Self.round($0.level), "dfs": $0.dfs] as [String: Any] },
                ])
            }
            return Self.content(Self.clean([
                "scanned_at": Self.isoOpt(an.lastScan), "networks": nets, "advice": adv,
                "names_hidden": an.namesHidden ? "macOS hides network names until NetRadar gets Location access; own network is guessed." : nil,
                "note": "Interference is the summed signal of overlapping neighbour networks (-100 dBm = clean). Changing the channel is only possible by the user in NetRadar.",
            ]))
        case "scan_now":
            await scanner.scan()
            return Self.content(["scanned_at": Self.isoOpt(scanner.lastScan), "online": scanner.online.count,
                                 "known": scanner.devices.count, "new_last_24h": scanner.online.filter(\.isNew).count])
        default:
            return Self.errorContent("Unknown tool: \(name)")
        }
    }

    private var routerHint: String {
        "No router data. The user has to sign in to the router in NetRadar (router state: \(scanner.routerState.text))."
    }

    // MARK: Adatok

    private func overview() -> [String: Any] {
        let s = history.summary(since: Date().addingTimeInterval(-24 * 3600))
        var o: [String: Any?] = [
            "app_version": UpdateChecker.currentVersion,
            "last_scan": Self.isoOpt(scanner.lastScan),
            "devices_online": scanner.online.count,
            "devices_known_offline": scanner.devices.filter { !$0.isOnline }.count,
            "devices_new_last_24h": scanner.online.filter(\.isNew).count,
            "router_state": scanner.routerState.text,
            "router_model": scanner.routerModel,
            "internet": [
                "online": history.outages.last.map { $0.end != nil } ?? true,
                "router_reachable": history.routerReachable,
                "latency_ms": history.latency,
                "availability_24h_percent": s.availability.map { ($0 * 1000).rounded() / 10 },
                "outages_24h": s.outageCount,
            ] as [String: Any?],
            "speed_mbps": trafficInfo(top: 0)["now_mbps"],
            "mobile": scanner.mobile.map { mobile($0, raw: false) },
            "data_plan": scanner.dataPlan.map(plan),
        ]
        if let i = scanner.info {
            let speed = NetworkProbe.linkSpeed(i.name).map { ($0 / 1_000_000).rounded() }
            o["this_mac"] = Self.clean(["interface": i.name, "ip": i.ip, "mac": i.mac, "subnet": i.cidr, "gateway": i.gateway,
                                        "connection": ConnectionType.currentMac(interface: i.name)?.rawValue,
                                        "link_speed_mbps": speed])
        }
        return Self.clean(o)
    }

    private func device(_ d: NetworkDevice) -> [String: Any] { device(d, detailed: false) }

    private func device(_ d: NetworkDevice, detailed: Bool) -> [String: Any] {
        var o: [String: Any?] = [
            "name": d.displayName, "ip": d.ip, "mac": d.mac.isEmpty ? nil : d.mac,
            "vendor": d.vendor, "type": d.kind.rawValue, "online": d.isOnline,
            "connection": d.connection?.rawValue,
            "latency_ms": d.latencyMs.map { ($0 * 10).rounded() / 10 },
            "down_mbps": d.routerDown.map(Self.mbps), "up_mbps": d.routerUp.map(Self.mbps),
            "is_this_mac": d.isSelf ? true : nil, "is_router": d.isGateway ? true : nil,
            "is_new": d.isNew ? true : nil, "private_mac": d.isRandomMAC ? true : nil,
            "last_seen": Self.iso(d.lastSeen),
        ]
        if detailed {
            o["first_seen"] = Self.iso(d.firstSeen)
            o["interface"] = d.interface
            o["names"] = Self.clean(["custom": d.customName, "router": d.routerName, "mdns": d.mdnsName,
                                     "netbios": d.netbiosName, "dns": d.hostname])
            o["type_set_by_user"] = d.customKind != nil
            o["online_seconds"] = d.onlineSeconds
            o["total_down_bytes"] = d.totalDown
            o["total_up_bytes"] = d.totalUp
            o["peak_down_mbps"] = d.maxDown.map(Self.mbps)
            if let lease = scanner.routerConfig?.leases.first(where: { $0.mac == d.mac.lowercased() }) {
                o["fixed_ip"] = lease.ip
            }
            o["recent_traffic_bytes_per_s"] = scanner.trafficHistory[d.id].map { Array($0.suffix(24)) }
        }
        return Self.clean(o)
    }

    private func mobile(_ m: MobileInfo, raw: Bool) -> [String: Any] {
        func cell(_ c: CellSignal) -> [String: Any]? {
            guard c.hasData else { return nil }
            return Self.clean(["rsrp_dbm": c.rsrp, "rsrq_db": c.rsrq, "sinr_db": c.snr, "band": c.band,
                               "pci": c.pci, "cell_id": c.cellID, "bars_0_4": c.bars, "quality": c.quality])
        }
        var o: [String: Any?] = [
            "link": m.linkType, "operator": m.operatorName, "router_level": m.level, "roaming": m.roaming,
            "nr_5g": cell(m.nr), "lte_4g": cell(m.lte),
            "carrier_aggregation": m.carrierAggregation, "downlink_bandwidths": m.downlinkBandwidths,
            "total_downlink_mhz": m.totalBandwidthMHz, "wan_ip": m.wanIP,
        ]
        if raw { o["raw"] = Dictionary(m.raw.map { ($0.path, $0.value) }, uniquingKeysWith: { a, _ in a }) }
        return Self.clean(o)
    }

    private func wifi() -> [String: Any] {
        if scanner.wifi.isEmpty { return ["error": routerHint] }
        let nets: [[String: Any]] = scanner.wifi.map { w in
            Self.clean([
                "ssid": w.ssid, "band": w.connection.rawValue, "interface": w.ifname, "enabled": w.enabled,
                "hidden": w.hidden, "encryption": w.encryption, "channel": w.channel, "auto_channel": w.autoChannel,
                "width_mhz": w.bandwidth, "tx_power": w.txPower, "wifi6": w.wifi6,
                "devices_online": scanner.devices.filter { $0.isOnline && $0.connection == w.connection }.count,
            ])
        }
        var ports: [[String: Any]] = []
        for (i, up) in scanner.lanPorts.enumerated() {
            ports.append(Self.clean(["port": i + 1, "link_up": up,
                                     "max_speed": scanner.lanPortMax[safe: i].flatMap { $0.isEmpty ? nil : $0 }]))
        }
        let mesh: [[String: Any]] = scanner.meshNodes.map {
            Self.clean(["name": $0.name, "ip": $0.ip, "mac": $0.mac, "hardware": $0.hardware, "location": $0.locale,
                        "backhaul": $0.backhaul, "devices_online": $0.clients])
        }
        let changes: [[String: Any]] = ChannelWatch.shared.events.prefix(30).map {
            ["time": Self.iso($0.date), "band": $0.band, "from_channel": $0.from, "to_channel": $0.to, "likely_radar_dfs": $0.likelyRadar]
        }
        return ["networks": nets, "lan_ports": ports, "mesh_nodes": mesh,
                "channel_changes": ["events": changes, "watching_since": Self.isoOpt(ChannelWatch.shared.since) as Any,
                                    "note": "Channel changes the router made on its own (not from NetRadar). likely_radar_dfs = it left a DFS channel, most likely because it detected radar."],
                "note": "max_speed is what the router port supports, not the negotiated speed of the plugged-in device."]
    }

    private func router() -> [String: Any] {
        var o: [String: Any?] = ["state": scanner.routerState.text, "model": scanner.routerModel, "hardware": scanner.routerHardware]
        if let s = scanner.routerStatus {
            o["status"] = Self.clean([
                "firmware": s.firmware, "cpu_load": s.cpuLoad, "cpu_cores": s.cpuCores, "memory_usage": s.memUsage,
                "memory_total": s.memTotal, "uptime_seconds": s.uptime, "clients_online": s.onlineCount,
            ])
        }
        if let c = scanner.routerConfig {
            o["config"] = Self.clean([
                "loaded_at": Self.iso(c.loadedAt),
                "fixed_ips": c.leases.map { ["mac": $0.mac, "ip": $0.ip, "name": $0.name] },
                "port_forwarding_enabled": c.forwardsEnabled,
                "port_forwards": c.forwards.map { ["name": $0.name, "protocol": $0.protoLabel, "external_port": $0.externalPort,
                                                   "ip": $0.ip, "internal_port": $0.internalPort] },
                "upnp_enabled": c.upnpOn,
                "upnp_mappings": c.upnp.map { ["name": $0.name, "protocol": $0.proto, "external_port": $0.externalPort,
                                               "ip": $0.ip, "internal_port": $0.internalPort] },
                "dmz_enabled": c.dmzOn, "dmz_ip": c.dmzIP,
                "qos_enabled": c.qosOn,
                "qos_limit_down_mbps": c.qosDownMbps > 0 ? c.qosDownMbps : nil,
                "qos_limit_up_mbps": c.qosUpMbps > 0 ? c.qosUpMbps : nil,
            ])
        } else {
            o["config"] = "Not loaded yet (open the router settings in NetRadar once, or sign in to the router)."
        }
        return Self.clean(o)
    }

    private func trafficInfo(top: Int) -> [String: Any] {
        var o: [String: Any?] = [:]
        if let s = scanner.routerStatus, s.wanDown != nil {
            o["now_mbps"] = ["down": Self.mbps(s.wanDown ?? 0), "up": Self.mbps(s.wanUp ?? 0), "source": "router (whole network)"]
            o["peak_mbps"] = ["down": s.wanMaxDown.map(Self.mbps), "up": s.wanMaxUp.map(Self.mbps)] as [String: Any?]
            o["total_since_router_start_bytes"] = ["down": s.wanTotalDown, "up": s.wanTotalUp, "uptime_seconds": s.uptime] as [String: Any?]
        } else if let t = traffic {
            o["now_mbps"] = ["down": Self.round(t.down), "up": Self.round(t.up), "source": "this Mac only"]
        }
        if let t = traffic {
            o["this_mac"] = ["down_mbps": Self.round(t.down), "up_mbps": Self.round(t.up),
                             "session_down_bytes": t.sessionDown, "session_up_bytes": t.sessionUp]
        }
        if top > 0 {
            func load(_ d: NetworkDevice) -> Double { (d.routerDown ?? 0) + (d.routerUp ?? 0) }
            let busiest: [NetworkDevice] = Array(scanner.online.filter { load($0) > 0 }.sorted { load($0) > load($1) }.prefix(top))
            var rows: [[String: Any]] = []
            for d in busiest {
                rows.append(["name": d.displayName, "ip": d.ip,
                             "down_mbps": Self.mbps(d.routerDown ?? 0), "up_mbps": Self.mbps(d.routerUp ?? 0)])
            }
            o["top_devices"] = rows
        }
        return Self.clean(o)
    }

    private func historyInfo(hours: Double) -> [String: Any] {
        let since = Date().addingTimeInterval(-hours * 3600)
        let s = history.summary(since: since)
        let cal = Calendar.current
        // óránkénti összesítés
        var buckets: [Date: (lat: [Double], loss: [Double], r5: [Double], s5: [Double])] = [:]
        for p in history.pings where p.t >= since {
            let k = cal.dateInterval(of: .hour, for: p.t)!.start
            var b = buckets[k] ?? ([], [], [], [])
            if let a = p.avg { b.lat.append(a) }
            b.loss.append(p.loss)
            buckets[k] = b
        }
        for p in history.signals where p.t >= since {
            let k = cal.dateInterval(of: .hour, for: p.t)!.start
            var b = buckets[k] ?? ([], [], [], [])
            if let r = p.r5 { b.r5.append(r) }
            if let x = p.s5 { b.s5.append(x) }
            buckets[k] = b
        }
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : Self.round(v.reduce(0, +) / Double(v.count)) }
        let hourly = buckets.keys.sorted().map { k -> [String: Any] in
            let b = buckets[k]!
            return Self.clean(["hour": Self.iso(k), "latency_ms": mean(b.lat),
                               "loss_percent": mean(b.loss.map { $0 * 100 }),
                               "rsrp_5g_dbm": mean(b.r5), "sinr_5g_db": mean(b.s5)])
        }
        return Self.clean([
            "window_hours": hours,
            "summary": Self.clean([
                "availability_percent": s.availability.map { ($0 * 10000).rounded() / 100 },
                "internet_outages": s.outageCount, "outage_seconds": Int(s.outageTime),
                "avg_latency_ms": s.avgLatency.map(Self.round), "max_latency_ms": s.maxLatency.map(Self.round),
                "avg_rsrp_5g_dbm": s.avgR5.map(Self.round), "avg_sinr_5g_db": s.avgS5.map(Self.round),
                "cell_changes": s.cellChanges,
            ]),
            "outages": history.outages.filter { ($0.end ?? Date()) >= since }.map {
                Self.clean(["kind": $0.kind.rawValue, "start": Self.iso($0.start), "end": $0.end.map { Self.iso($0) },
                            "seconds": Int($0.duration), "ongoing": $0.end == nil ? true : nil])
            },
            "cell_changes": history.cellChanges.filter { $0.t >= since }.map { ["time": Self.iso($0.t), "change": $0.text] },
            "hourly": hourly,
        ])
    }

    private func plan(_ p: DataPlan) -> [String: Any] {
        Self.clean([
            "type": ["day_pass", "monthly_limit", "monthly_unlimited"][safe: p.planType] ?? "unknown",
            "monitoring": p.monitorOn, "used_gb": Self.round(p.usedGB),
            "limit_gb": p.hasLimit ? p.limitGB : nil, "total_gb": p.totalGB > 0 ? p.totalGB : nil,
            "used_percent": p.hasLimit ? Self.round(p.fraction * 100) : nil,
            "reset_day_of_month": p.planType == 1 ? p.beginDay : nil,
            "next_reset": p.nextReset.map { Self.iso($0) },
            "over_use_action": p.overUseAction == 1 ? "warn_and_block_mobile_data" : "warn_only",
        ])
    }

    // MARK: Formázás

    static func content(_ obj: Any) -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false]
    }

    static func errorContent(_ msg: String) -> [String: Any] {
        ["content": [["type": "text", "text": msg]], "isError": true]
    }

    static func clean(_ d: [String: Any?]) -> [String: Any] { d.compactMapValues { $0 } }
    static func mbps(_ bytesPerSec: Double) -> Double { round(bytesPerSec * 8 / 1_000_000) }
    static func round(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    private static let isoFmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.timeZone = .current; f.formatOptions = [.withInternetDateTime]; return f
    }()
    static func iso(_ d: Date) -> String { isoFmt.string(from: d) }
    static func isoOpt(_ d: Date?) -> String? { d.map { isoFmt.string(from: $0) } }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Beállítások kártya

struct MCPSettings: View {
    @ObservedObject var server = MCPServer.shared
    @AppStorage(MCPConfig.enabledKey) private var enabled = false
    @AppStorage(MCPConfig.smsKey) private var shareSMS = false
    @State private var copied: String?
    @State private var showToken = false

    var body: some View {
        Card(title: tr("MCP SZERVER · AI ASSZISZTENS")) {
            Toggle(tr("Bekapcsolva"), isOn: $enabled)
                .onChange(of: enabled) { _, _ in server.apply() }
            Text(tr("Az AI-asszisztens (pl. Claude) csak olvasni tudja a NetRadar adatait: eszközök, router, jel, forgalom, előzmények. Csak erről a Macről érhető el, tokennel. A router beállításait nem tudja módosítani, jelszavakat nem lát."))
                .font(.system(size: 11)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            if enabled {
                HStack(spacing: 6) {
                    Circle().fill(server.running ? Theme.green : Theme.orange).frame(width: 7, height: 7)
                    Text(server.running ? tr("Fut · \(MCPConfig.url)") : (server.lastError ?? tr("Indul…")))
                        .font(.system(size: 11)).monospaced()
                }
                if server.requestCount > 0 {
                    Text(tr("Kérések: \(server.requestCount)") + (server.lastClient.map { " · \($0)" } ?? ""))
                        .font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
                Toggle(tr("SMS-ek megosztása"), isOn: $shareSMS)
                    .toggleStyle(.checkbox).font(.system(size: 12))
                VStack(alignment: .leading, spacing: 6) {
                    copyButton(tr("Claude Code parancs másolása"), MCPConfig.claudeCodeCommand, id: "code")
                    copyButton(tr("Claude Desktop beállítás másolása"), MCPConfig.desktopConfig, id: "desktop")
                    HStack {
                        copyButton(tr("Token másolása"), MCPConfig.token, id: "token")
                        Button(tr("Új token")) { MCPConfig.regenerateToken(); copied = nil }
                            .controlSize(.small)
                            .help(tr("A régi token azonnal érvényét veszti; a Claude Code-ban újra hozzá kell adni."))
                    }
                }
                if let c = copied {
                    Text(c).font(.system(size: 11)).foregroundStyle(Theme.green)
                }
            }
        }
    }

    private func copyButton(_ title: String, _ value: String, id: String) -> some View {
        Button(title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = tr("Vágólapra másolva.")
        }
        .controlSize(.small)
    }
}

// MARK: - stdio híd (Claude Desktop és más stdio-s kliensek)
//
// `NetRadar --mcp`: soronként JSON-RPC üzenetet olvas a stdin-ről, továbbküldi a futó NetRadar
// HTTP szerverének (tokennel), a választ a stdout-ra írja. Ha a NetRadar nem fut, elindítja.

enum MCPBridge {
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let token = CFPreferencesCopyAppValue(MCPConfig.tokenKey as CFString, MCPConfig.bundleID as CFString) as? String
        var launched = false
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            var result = post(trimmed, token: token)
            if case .unreachable = result, !launched {
                launched = true
                launchApp()
                for _ in 0..<30 {
                    Thread.sleep(forTimeInterval: 0.5)
                    result = post(trimmed, token: token)
                    if case .unreachable = result { continue }
                    break
                }
            }
            switch result {
            case .ok(let data):
                if !data.isEmpty, let s = String(data: data, encoding: .utf8) { print(s) }
            case .unreachable, .httpError:
                // csak kérésre válaszolunk hibával (értesítésre nem)
                guard let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
                      let id = obj["id"] else { continue }
                let msg: String
                if case .httpError(let code) = result, code == 401 {
                    msg = "NetRadar rejected the token. Open NetRadar › Settings › MCP server and copy the Claude Desktop config again."
                } else {
                    msg = "NetRadar's MCP server is not reachable. Open NetRadar and turn on Settings › MCP server."
                }
                let err = MCPServer.rpcError(id, -32000, msg)
                if let d = try? JSONSerialization.data(withJSONObject: err), let s = String(data: d, encoding: .utf8) { print(s) }
            }
        }
        exit(0)
    }

    enum PostResult { case ok(Data), unreachable, httpError(Int) }

    static func post(_ body: String, token: String?) -> PostResult {
        var req = URLRequest(url: URL(string: MCPConfig.url)!)
        req.httpMethod = "POST"
        req.httpBody = Data(body.utf8)
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let sem = DispatchSemaphore(value: 0)
        var out: PostResult = .unreachable
        URLSession.shared.dataTask(with: req) { data, resp, error in
            if let http = resp as? HTTPURLResponse {
                out = (200..<300).contains(http.statusCode) ? .ok(http.statusCode == 202 ? Data() : (data ?? Data())) : .httpError(http.statusCode)
            } else {
                out = .unreachable
            }
            _ = error
            sem.signal()
        }.resume()
        sem.wait()
        return out
    }

    /// A futtatott bináris saját .app csomagját indítja el a háttérben.
    static func launchApp() {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = app.pathExtension == "app" ? ["-g", app.path] : ["-g", "-b", MCPConfig.bundleID]
        try? p.run()
        p.waitUntilExit()
    }
}
