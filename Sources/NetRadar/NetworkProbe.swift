import Foundation
import Darwin

// MARK: - Parancsfuttatás

enum Shell {
    /// Lefuttat egy programot és visszaadja a standard kimenetét. Időtúllépéskor leállítja.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 10) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                // autoreleasepool + explicit close: különben a pipe-ok fájlleírói felhalmozódnak
                let result: String = autoreleasepool {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: path)
                    p.arguments = args
                    let pipe = Pipe()
                    p.standardOutput = pipe
                    p.standardError = FileHandle.nullDevice
                    do { try p.run() } catch {
                        NSLog("NetRadar: nem indítható %@: %@", path, error.localizedDescription)
                        try? pipe.fileHandleForReading.close()
                        try? pipe.fileHandleForWriting.close()
                        return ""
                    }
                    try? pipe.fileHandleForWriting.close()
                    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    try? pipe.fileHandleForReading.close()
                    p.waitUntilExit()
                    killer.cancel()
                    return String(decoding: data, as: UTF8.self)
                }
                cont.resume(returning: result)
            }
        }
    }
}

/// Párhuzamos feldolgozás korlátozott számú egyidejű feladattal.
func concurrentMap<T: Sendable, R: Sendable>(
    _ items: [T], limit: Int, _ body: @escaping @Sendable (T) async -> R
) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        func add() {
            guard next < items.count else { return }
            let i = next, item = items[i]
            next += 1
            group.addTask { (i, await body(item)) }
        }
        for _ in 0..<min(limit, items.count) { add() }
        while let (i, r) = await group.next() {
            results[i] = r
            add()
        }
        return results.compactMap { $0 }
    }
}

// MARK: - Hálózati felderítés

struct ARPEntry: Sendable {
    let ip: String
    let mac: String
    let interface: String
}

struct NameResult: Sendable {
    var hostname: String?
    var mdns: String?
    var netbios: String?
}

enum NetworkProbe {

    /// Alapértelmezett útvonal interfésze, IP-je, maszkja, MAC-je és az átjáró.
    static func interfaceInfo() async -> InterfaceInfo? {
        let route = await Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 3)
        var gateway: String?
        var ifName: String?
        for line in route.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("gateway:") { gateway = t.dropFirst(8).trimmingCharacters(in: .whitespaces) }
            if t.hasPrefix("interface:") { ifName = t.dropFirst(10).trimmingCharacters(in: .whitespaces) }
        }
        let addrs = interfaceAddresses()
        let name = ifName ?? addrs.keys.sorted().first { $0.hasPrefix("en") && addrs[$0]?.ip != nil }
        guard let name, let a = addrs[name], let ip = a.ip else { return nil }
        return InterfaceInfo(name: name, ip: ip, netmask: a.mask ?? "255.255.255.0", mac: a.mac ?? "", gateway: gateway)
    }

    struct Addr { var ip: String?; var mask: String?; var mac: String? }

    /// Az interfész kapcsolati sebessége bit/s-ban (kábelnél a megtárgyalt 100/1000 Mbit/s,
    /// WiFi-nél az aktuális adatsebesség). nil, ha a rendszer nem tudja.
    static func linkSpeed(_ name: String) -> Double? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, Int32(sa.pointee.sa_family) == AF_LINK,
                  String(cString: ifa.ifa_name) == name,
                  let data = ifa.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            let b = Double(data.pointee.ifi_baudrate)
            return b > 0 ? b : nil
        }
        return nil
    }

    static func interfaceAddresses() -> [String: Addr] {
        var result: [String: Addr] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return result }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr else { continue }
            let name = String(cString: ifa.ifa_name)
            var entry = result[name] ?? Addr()
            switch Int32(sa.pointee.sa_family) {
            case AF_INET:
                entry.ip = sockaddrToString(sa)
                if let m = ifa.ifa_netmask { entry.mask = sockaddrToString(m) }
            case AF_LINK:
                sa.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { sdl in
                    let nlen = Int(sdl.pointee.sdl_nlen), alen = Int(sdl.pointee.sdl_alen)
                    guard alen == 6 else { return }
                    let off = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8
                    let base = UnsafeRawPointer(sdl).advanced(by: off + nlen)
                    let bytes = (0..<6).map { base.load(fromByteOffset: $0, as: UInt8.self) }
                    entry.mac = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                }
            default: break
            }
            result[name] = entry
        }
        return result
    }

    private static func sockaddrToString(_ sa: UnsafeMutablePointer<sockaddr>) -> String? {
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let r = getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST)
        return r == 0 ? String(cString: buf) : nil
    }

    /// A végigpingelendő címek. Nagy alhálózatnál a saját /22-re korlátoz.
    static func hostRange(ip: String, mask: String) -> [String] {
        guard let i = IPv4.parse(ip), var m = IPv4.parse(mask) else { return [] }
        if m.nonzeroBitCount < 22 { m = 0xFFFF_FC00 }
        let net = i & m, bcast = net | ~m
        guard bcast > net + 1 else { return [] }
        return ((net + 1)..<bcast).filter { $0 != i }.map(IPv4.format)
    }

    /// Minden címet megpingel (ez egyben feltölti az ARP-táblát is). Visszaadja a válaszidőket.
    static func pingSweep(_ hosts: [String], progress: @escaping @Sendable (Double) -> Void) async -> [String: Double] {
        let counter = Counter()
        let total = Double(max(hosts.count, 1))
        let results: [(String, Double?)] = await concurrentMap(hosts, limit: 64) { host in
            let out = await Shell.run("/sbin/ping", ["-n", "-c", "1", "-W", "800", host], timeout: 3)
            let done = await counter.increment()
            progress(Double(done) / total)
            return (host, parsePingTime(out))
        }
        var dict: [String: Double] = [:]
        for (h, t) in results { if let t { dict[h] = t } }
        return dict
    }

    static func ping(_ host: String) async -> Double? {
        parsePingTime(await Shell.run("/sbin/ping", ["-n", "-c", "3", "-i", "0.2", "-W", "1000", host], timeout: 5))
    }

    private static func parsePingTime(_ out: String) -> Double? {
        guard let r = out.range(of: #"time=([0-9.]+)"#, options: .regularExpression) else { return nil }
        return Double(out[r].dropFirst(5))
    }

    static func arpTable() async -> [ARPEntry] {
        if let direct = ARPTable.read(), !direct.isEmpty { return direct }
        let out = await Shell.run("/usr/sbin/arp", ["-an"], timeout: 5)
        let re = try! NSRegularExpression(pattern: #"\(([\d.]+)\) at ([0-9a-fA-F:]+) on (\w+)"#)
        var entries: [ARPEntry] = []
        for line in out.split(separator: "\n") {
            let s = String(line)
            guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges == 4,
                  let r1 = Range(m.range(at: 1), in: s), let r2 = Range(m.range(at: 2), in: s), let r3 = Range(m.range(at: 3), in: s)
            else { continue }
            let mac = MAC.normalize(String(s[r2]))
            if mac == "ff:ff:ff:ff:ff:ff" || mac.hasPrefix("01:00:5e") || mac.split(separator: ":").count != 6 { continue }
            entries.append(ARPEntry(ip: String(s[r1]), mac: mac, interface: String(s[r3])))
        }
        return entries
    }

    // MARK: Névfeloldás

    static func resolveNames(ip: String) async -> NameResult {
        async let rdns = digName(["-x", ip])
        async let mdns = digName(["-p", "5353", "@\(ip)", "-x", ip])
        async let nb = netbiosName(ip)
        return await NameResult(hostname: rdns, mdns: mdns, netbios: nb)
    }

    private static func digName(_ args: [String]) async -> String? {
        let out = await Shell.run("/usr/bin/dig", ["+short", "+time=1", "+tries=1"] + args, timeout: 3)
        return out.split(separator: "\n").map(String.init).first { !$0.hasPrefix(";") && !$0.isEmpty }
    }

    private static func netbiosName(_ ip: String) async -> String? {
        let out = await Shell.run("/usr/bin/smbutil", ["status", ip], timeout: 2.5)
        for line in out.split(separator: "\n") where line.hasPrefix("Server:") {
            let n = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
            return n.isEmpty ? nil : n
        }
        return nil
    }
}

actor Counter {
    private var value = 0
    func increment() -> Int { value += 1; return value }
}
