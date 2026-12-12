import Foundation

/// What checking one address found.
struct DetectedDevice: Identifiable, Equatable {
    let ip: String
    var isPS5 = false           // answered Sony's device-discovery request
    var name: String?
    var inRestMode = false
    var loaderRunning = false   // ELF loader port (9021) is open
    var answered = false        // something is there, even if it isn't a PS5

    var id: String { ip }
    var title: String { name ?? (isPS5 ? "PS5" : "ELF loader device") }
    /// Worth offering a Connect button for.
    var connectable: Bool { isPS5 || loaderRunning }

    var summary: String {
        if loaderRunning { return "ELF loader ready" }
        if inRestMode { return "In rest mode" }
        return "ELF loader not running"
    }
}

/// Finds PS5s with the same request Remote Play uses (UDP port 9302), so a console
/// shows up even when its ELF loader isn't running. Sent to each address directly.
enum PlayStationDiscovery {
    struct Reply: Sendable {
        let name: String?
        let inRestMode: Bool
    }

    /// Asks every address in `hosts` and returns the PS5s that answered, keyed by IP.
    nonisolated static func search(_ hosts: [String], wait: Double) async -> [String: Reply] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: blockingSearch(hosts, wait: wait))
            }
        }
    }

    nonisolated private static func blockingSearch(_ hosts: [String], wait: Double) -> [String: Reply] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }
        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))

        let request = Array("SRCH * HTTP/1.1\ndevice-discovery-protocol-version:00030010\n\n".utf8)
        func sendAll() {
            for host in hosts {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = UInt16(9302).bigEndian
                guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { continue }
                withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = sendto(fd, request, request.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var replies: [String: Reply] = [:]
        let wanted = Set(hosts)
        let start = Date()
        var resent = false
        sendAll()
        while Date().timeIntervalSince(start) < wait {
            if !resent, Date().timeIntervalSince(start) > 0.6 {
                sendAll()           // UDP can drop packets, so ask twice
                resent = true
            }
            var buffer = [UInt8](repeating: 0, count: 1024)
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, 0, $0, &fromLength)
                }
            }
            guard count > 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: text)
            if wanted.contains(ip), let reply = parse(String(decoding: buffer[0..<count], as: UTF8.self)) {
                replies[ip] = reply
            }
        }
        return replies
    }

    /// A reply looks like HTTP: a status line ("200 Ok", or "620 Server Standby" in
    /// rest mode) followed by "key:value" lines.
    nonisolated private static func parse(_ reply: String) -> Reply? {
        let lines = reply.split(whereSeparator: \.isNewline).map(String.init)
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 {
                fields[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        guard fields["host-type"] == "PS5" else { return nil }
        return Reply(name: fields["host-name"], inRestMode: lines.first?.contains("620") ?? false)
    }
}
