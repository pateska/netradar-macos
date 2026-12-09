import Foundation
import Darwin

/// Az ARP-tábla kiolvasása közvetlenül a kernelből (sysctl), az app saját
/// "Helyi hálózat" engedélyével – nem külső `arp` parancson keresztül.
enum ARPTable {
    static func read() -> [ARPEntry]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, 0x400 /* RTF_LLINFO */]
        var needed = 0
        guard sysctl(&mib, u_int(mib.count), nil, &needed, nil, 0) == 0 else { return nil }
        if needed == 0 { return [] }
        var buf = [UInt8](repeating: 0, count: needed + 512)
        needed = buf.count
        guard sysctl(&mib, u_int(mib.count), &buf, &needed, nil, 0) == 0 else { return nil }

        var result: [ARPEntry] = []
        buf.withUnsafeBytes { raw in
            let hdrSize = MemoryLayout<rt_msghdr>.size
            var off = 0
            while off + hdrSize <= needed {
                let msglen = Int(raw.loadUnaligned(fromByteOffset: off, as: UInt16.self))
                guard msglen > 0 else { break }
                defer { off += msglen }

                let sinOff = off + hdrSize
                guard sinOff + MemoryLayout<sockaddr_in>.size <= needed else { continue }
                let sin = raw.loadUnaligned(fromByteOffset: sinOff, as: sockaddr_in.self)
                guard Int32(sin.sin_family) == AF_INET else { continue }
                let a = UInt32(bigEndian: sin.sin_addr.s_addr)
                let ip = IPv4.format(a)

                let sinLen = max(Int(sin.sin_len), 4)
                let sdlOff = sinOff + ((sinLen + 3) & ~3)
                guard sdlOff + 8 <= needed else { continue }
                let sdlIndex = raw.loadUnaligned(fromByteOffset: sdlOff + 2, as: UInt16.self)
                let nlen = Int(raw[sdlOff + 5])
                let alen = Int(raw[sdlOff + 6])
                guard alen == 6, sdlOff + 8 + nlen + 6 <= needed else { continue }
                let macBytes = (0..<6).map { raw[sdlOff + 8 + nlen + $0] }
                let mac = macBytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                if mac == "ff:ff:ff:ff:ff:ff" || mac == "00:00:00:00:00:00" || mac.hasPrefix("01:00:5e") { continue }

                var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                let ifName = if_indextoname(UInt32(sdlIndex), &nameBuf) != nil ? String(cString: nameBuf) : "?"
                result.append(ARPEntry(ip: ip, mac: mac, interface: ifName))
            }
        }
        return result
    }
}
