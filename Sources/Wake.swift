import Foundation
import IOKit.pwr_mgt

// Waking the other Mac. A Mac whose display is off but which is still awake is woken
// by declaring user activity when remote input arrives. A Mac that is fully asleep can
// only be reached by a Wake-on-LAN magic packet ("Wake for network access").
enum Wake {
    // Hardware addresses of this Mac's Ethernet and Wi-Fi interfaces, as "aa:bb:cc:dd:ee:ff".
    static func localHardware() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found = [String]()
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en"), let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK)
            else { continue }
            let mac = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { pointer -> String? in
                let dl = pointer.pointee
                guard dl.sdl_alen == 6 else { return nil }
                return withUnsafeBytes(of: pointer.pointee.sdl_data) { raw -> String in
                    let bytes = raw[Int(dl.sdl_nlen)..<Int(dl.sdl_nlen) + 6]
                    return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                }
            }
            if let mac, mac != "00:00:00:00:00:00", !found.contains(mac) { found.append(mac) }
        }
        return found
    }

    static func magicPacket(_ mac: String) -> [UInt8]? {
        let bytes = mac.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }
        return [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in bytes }
    }

    // Broadcast on every IPv4 network this Mac is attached to.
    static func send(to hardware: [String]) {
        let packets = hardware.compactMap(magicPacket)
        guard !packets.isEmpty else { return }
        var targets: Set<UInt32> = [INADDR_BROADCAST]
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
                let item = entry.pointee
                guard item.ifa_flags & UInt32(IFF_BROADCAST) != 0, let address = item.ifa_dstaddr,
                    address.pointee.sa_family == UInt8(AF_INET)
                else { continue }
                let target = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                targets.insert(UInt32(bigEndian: target))
            }
            freeifaddrs(list)
        }
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return }
        defer { close(socket) }
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        for target in targets {
            for port: UInt16 in [9, 7] {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = port.bigEndian
                address.sin_addr.s_addr = target.bigEndian
                for packet in packets {
                    _ = packet.withUnsafeBytes { bytes in
                        withUnsafePointer(to: &address) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(socket, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }
            }
        }
    }

    // Turn the display on as if the user touched this Mac.
    private static var lastActivity = Date.distantPast
    private static var activityID = IOPMAssertionID(0)
    static func displayActivity() {
        guard Date().timeIntervalSince(lastActivity) > 1 else { return }
        lastActivity = Date()
        #if !TESTING
            _ = IOPMAssertionDeclareUserActivity("MacBridge remote input" as CFString, kIOPMUserActiveLocal, &activityID)
        #endif
    }
}
