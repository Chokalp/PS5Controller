import Foundation
import Network

/// One reading from the console.
nonisolated struct FanReading: Sendable, Equatable, Identifiable {
    var time: Date
    var cpu: Int?               // °C
    var soc: Int?               // °C
    var fanPercent: Int?        // how hard the fan is working
    var target: Int?            // what the fan chip is aiming for, °C
    var stock: Int?             // the console's own target, °C

    var id: Date { time }
    /// The number worth watching: whichever sensor is hotter.
    var temperature: Int? { [cpu, soc].compactMap { $0 }.max() }
}

/// Talks to the PS5 Upload that's already running, through its web page's API
/// (port 9180). Reading and setting the fan this way needs no restart and sends nothing
/// to the ELF loader. PS5 Upload only answers other devices when "Allow other devices
/// on the network" is on in its settings.
nonisolated struct FanWeb: Sendable {
    static let defaultPort: UInt16 = 9180

    var host: String
    var port = FanWeb.defaultPort

    func read() async throws -> FanReading {
        try await fan("/api/fan", "{}")
    }

    /// Applies at once, and PS5 Upload saves it to its fan file.
    func setTarget(_ celsius: Int) async throws -> FanReading {
        guard FanSetting.range.contains(celsius) else {
            throw FTPError(message: "\(celsius) °C is outside the safe range.")
        }
        return try await fan("/api/fan/set", "{\"target_c\":\(celsius)}")
    }

    /// Hands the fan back to the console.
    func useConsoleDefault() async throws -> FanReading {
        try await fan("/api/fan/set", "{\"stock\":true}")
    }

    // MARK: protocol

    /// A hiccup worth one more try: a dropped connection, a stale token, a busy PS5.
    private struct Hiccup: Error { let message: String }

    /// The token is the same for as long as PS5 Upload runs, so it's fetched once.
    private final class Tokens: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func get(_ host: String) -> String? { lock.withLock { values[host] } }
        func set(_ token: String?, for host: String) { lock.withLock { values[host] = token } }
    }
    private static let tokens = Tokens()

    private func fan(_ path: String, _ body: String) async throws -> FanReading {
        do {
            return try await send(path, body, newToken: false)
        } catch let first as Hiccup {
            _ = first
            try await Task.sleep(for: .milliseconds(700))
            do {
                return try await send(path, body, newToken: true)
            } catch let second as Hiccup {
                throw FTPError(message: second.message)
            }
        }
    }

    private func send(_ path: String, _ body: String, newToken: Bool) async throws -> FanReading {
        var token = newToken ? nil : Self.tokens.get(host)
        if token == nil {
            let (status, data) = try await request("GET", "/api/token", token: nil, body: "")
            guard status == 200, let fetched = Self.json(data)["token"] as? String,
                  !fetched.isEmpty, fetched.allSatisfy(\.isHexDigit) else {
                throw Hiccup(message: "PS5 Upload didn't let the app in (\(status)).")
            }
            Self.tokens.set(fetched, for: host)
            token = fetched
        }
        let (status, data) = try await request("POST", path, token: token, body: body)
        let reply = Self.json(data)
        let problem = reply["error"] as? String ?? ""
        if status == 401 || status == 429 || status >= 500 {
            Self.tokens.set(nil, for: host)
            throw Hiccup(message: Self.explain(status, problem))
        }
        guard status == 200 else { throw FTPError(message: Self.explain(status, problem)) }
        guard reply["min_c"] != nil else { throw FTPError(message: "PS5 Upload sent a reply the app doesn't understand.") }

        func number(_ key: String) -> Int? {
            guard let value = (reply[key] as? NSNumber)?.intValue, value > 0 else { return nil }
            return value
        }
        return FanReading(time: Date(), cpu: number("cpu_c"), soc: number("soc_c"),
                          fanPercent: (reply["duty_pct"] as? NSNumber).map(\.intValue).flatMap { (0...100).contains($0) ? $0 : nil },
                          target: number("target_c"), stock: number("stock_c"))
    }

    private static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func explain(_ status: Int, _ error: String) -> String {
        switch error {
        case "fan_above_stock": "That's hotter than your PS5's own limit, so PS5 Upload refused it."
        case "fan_restore_needs_restart": "Done, but your PS5 only goes back to its own setting after a restart."
        case "slow_down": "PS5 Upload asked the app to slow down. Try again in a moment."
        default: "PS5 Upload said no (\(status) \(error))."
        }
    }

    /// A very small HTTP request. (URLSession would block plain HTTP.)
    private func request(_ method: String, _ path: String, token: String?, body: String) async throws -> (Int, Data) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw FTPError(message: "Invalid port.") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "ps5controller.fanweb")
        let timeout = DispatchWorkItem { @Sendable in connection.cancel() }
        queue.asyncAfter(deadline: .now() + 6, execute: timeout)
        defer {
            timeout.cancel()
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        connection.stateUpdateHandler = { state in
            if case .waiting = state { connection.cancel() }        // refused or unreachable
        }
        connection.start(queue: queue)

        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\n"
        if let token { head += "X-PS5U-Token: \(token)\r\n" }
        if method == "POST" { head += "Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n" }
        let message = Data((head + "\r\n" + body).utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: message, completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: Hiccup(message: "Couldn't reach PS5 Upload.")) }
                else { continuation.resume() }
            })
        }

        var received = Data()
        while received.count < 100_000 {
            let (chunk, done): (Data, Bool) = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
                    if let data, !data.isEmpty { continuation.resume(returning: (data, isComplete)) }
                    else if error != nil { continuation.resume(throwing: Hiccup(message: "PS5 Upload stopped answering.")) }
                    else { continuation.resume(returning: (Data(), true)) }
                }
            }
            received.append(chunk)
            if let reply = Self.parse(received, finished: done) { return reply }
            if done { break }
        }
        throw Hiccup(message: "PS5 Upload stopped answering.")
    }

    /// Returns the status and body once the whole reply has arrived.
    static func parse(_ data: Data, finished: Bool) -> (Int, Data)? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[data.startIndex..<split.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        guard words.count >= 2, let status = Int(words[1]) else { return nil }
        let body = Data(data[split.upperBound...])
        let length = lines.first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) }
        if let length { return body.count >= length ? (status, Data(body.prefix(length))) : nil }
        return finished ? (status, body) : nil
    }
}
