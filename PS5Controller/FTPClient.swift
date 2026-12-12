import Foundation
import Network

/// One item in an FTP folder.
nonisolated struct FTPEntry: Identifiable, Hashable, Sendable {
    let name: String
    let isFolder: Bool
    let size: Int64
    var permissions = ""            // e.g. "drwxrwxrwx"
    var changed = ""                // e.g. "Dec 11 04:02", as the server reports it (UTC)
    var id: String { name }
    var isLink: Bool { permissions.first == "l" }
    /// Devices, pipes and sockets. Reading these can hang or crash the console.
    var isSpecial: Bool { "bcps".contains(permissions.first ?? "-") }
}

nonisolated struct FTPSettings: Sendable {
    var host: String
    var port: UInt16
    var username: String
    var password: String
}

nonisolated struct FTPError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// A small FTP client: browse, transfer, rename, copy and delete. Passive mode, binary
/// transfers. Make one per operation and `close()` it when done.
actor FTPClient {
    private let settings: FTPSettings
    private let control: NWConnection
    private let queue = DispatchQueue(label: "ps5controller.ftp")
    private var buffer = Data()

    init(_ settings: FTPSettings) throws {
        self.settings = settings
        control = try Self.makeConnection(settings.host, settings.port)
    }

    nonisolated func close() { control.cancel() }

    // MARK: operations

    func logIn() async throws {
        try await start(control)
        try require(await readReply(), 2)
        var reply = try await command("USER \(settings.username)")
        if reply.code == 331 { reply = try await command("PASS \(settings.password)") }
        guard reply.code / 100 == 2 else {
            throw FTPError(message: "The server rejected that username or password.")
        }
        try require(await command("TYPE I"), 2)
    }

    func list(_ folder: String) async throws -> [FTPEntry] {
        try require(await command("CWD \(folder)"), 2)
        let data = try await openDataConnection()
        defer { data.cancel() }
        try require(await command("LIST"), 1)
        var listing = Data()
        while true {
            let (chunk, done) = try await receive(data)
            listing.append(chunk)
            if done { break }
        }
        try require(await readReply(), 2)
        return Self.parseListing(String(decoding: listing, as: UTF8.self))
    }

    func download(_ path: String, to destination: URL, progress: @Sendable (Int64) -> Void) async throws {
        let data = try await openDataConnection()
        defer { data.cancel() }
        try require(await command("RETR \(path)"), 1)
        FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: nil)
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let (chunk, done) = try await receive(data)
            try file.write(contentsOf: chunk)
            total += Int64(chunk.count)
            progress(total)
            if done { break }
        }
        try require(await readReply(), 2)
    }

    func upload(_ source: URL, to path: String, progress: @Sendable (Int64) -> Void) async throws {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let data = try await openDataConnection()
        defer { data.cancel() }
        try require(await command("STOR \(path)"), 1)
        var total: Int64 = 0
        while let chunk = try file.read(upToCount: 65_536), !chunk.isEmpty {
            try Task.checkCancellation()
            try await send(data, chunk)
            total += Int64(chunk.count)
            progress(total)
        }
        try await send(data, nil, last: true)       // end of file
        try require(await readReply(), 2)
    }

    /// Reads up to `limit` bytes from the start of a file, for previews.
    func read(_ path: String, limit: Int) async throws -> (data: Data, complete: Bool) {
        let data = try await openDataConnection()
        defer { data.cancel() }
        try require(await command("RETR \(path)"), 1)
        var contents = Data()
        while true {
            try Task.checkCancellation()
            let (chunk, done) = try await receive(data)
            contents.append(chunk)
            if contents.count > limit { return (Data(contents.prefix(limit)), false) }
            if done { break }
        }
        try require(await readReply(), 2)
        return (contents, true)
    }

    func rename(_ path: String, to newPath: String) async throws {
        try require(await command("RNFR \(path)"), 3)
        try require(await command("RNTO \(newPath)"), 2)
    }

    func makeFolder(_ path: String) async throws {
        try require(await command("MKD \(path)"), 2)
    }

    func deleteFile(_ path: String) async throws {
        try require(await command("DELE \(path)"), 2)
    }

    /// Deletes a folder and everything in it.
    ///
    /// The PS5's server lists a shortcut (symlink) to a folder as an ordinary folder, so
    /// always try DELE first: it removes a shortcut without touching what it points to.
    /// Only go inside when the server says this really is a folder with things in it.
    func deleteFolder(_ path: String, depth: Int = 0, report: @Sendable (String) -> Void) async throws {
        try Task.checkCancellation()
        guard depth < 32 else { throw FTPError(message: "Those folders are nested too deeply.") }
        let reply = try await command("DELE \(path)")
        if reply.code / 100 == 2 { return }                 // a shortcut, or an empty folder
        let reason = reply.text.lowercased()
        guard ["not empty", "is a directory", "not permitted"].contains(where: { reason.contains($0) }) else {
            throw FTPError(message: "Server said: \(reply.text)")
        }
        for child in try await list(path) {
            try Task.checkCancellation()
            report(child.name)
            let childPath = Self.join(path, child.name)
            if child.isFolder {
                try await deleteFolder(childPath, depth: depth + 1, report: report)
            } else {
                try await deleteFile(childPath)
            }
        }
        try require(await command("RMD \(path)"), 2)
    }

    /// The server has no copy command, so each file comes down to the phone and goes
    /// back up. `destination` must not exist yet.
    func copy(_ path: String, isFolder: Bool, to destination: String, depth: Int = 0,
              report: @Sendable (String) -> Void, progress: @Sendable (Int64) -> Void) async throws {
        try Task.checkCancellation()
        guard depth < 32 else { throw FTPError(message: "Those folders are nested too deeply.") }
        if isFolder {
            let contents = try await list(path)
            try await makeFolder(destination)
            for child in contents where !child.isSpecial {
                try await copy(Self.join(path, child.name), isFolder: child.isFolder,
                               to: Self.join(destination, child.name), depth: depth + 1,
                               report: report, progress: progress)
            }
        } else {
            let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let name = (path as NSString).lastPathComponent
            report("Reading \(name)")
            try await download(path, to: temporary, progress: progress)
            report("Writing \(name)")
            try await upload(temporary, to: destination, progress: progress)
        }
    }

    nonisolated static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    // MARK: protocol

    private struct Reply {
        let code: Int
        let text: String
    }

    private func command(_ text: String) async throws -> Reply {
        guard !text.contains(where: \.isNewline) else { throw FTPError(message: "Names can't contain line breaks.") }
        try await send(control, Data((text + "\r\n").utf8))
        return try await readReply()
    }

    private func readReply() async throws -> Reply {
        let first = try await readLine()
        guard first.count >= 3, let code = Int(first.prefix(3)) else {
            throw FTPError(message: "That doesn't look like an FTP server.")
        }
        if first.dropFirst(3).first == "-" {            // multi-line reply
            while !(try await readLine()).hasPrefix("\(code) ") {}
        }
        return Reply(code: code, text: first)
    }

    private func readLine() async throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: newline)...])
                return line.trimmingCharacters(in: .newlines)
            }
            let (chunk, done) = try await receive(control)
            buffer.append(chunk)
            if done && chunk.isEmpty { throw FTPError(message: "The FTP server closed the connection.") }
        }
    }

    /// The first digit of a reply says how it went: 1 = starting, 2 = done.
    private func require(_ reply: Reply, _ firstDigit: Int) throws {
        guard reply.code / 100 == firstDigit else { throw FTPError(message: "Server said: \(reply.text)") }
    }

    /// Passive mode: the server tells us a second port to connect to for the data.
    private func openDataConnection() async throws -> NWConnection {
        let reply = try await command("PASV")
        try require(reply, 2)
        let numbers = reply.text.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            .split(separator: ",")
            .compactMap { UInt8($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 6 else { throw FTPError(message: "Couldn't understand: \(reply.text)") }
        // Use the address we're already talking to; some servers report a wrong one.
        let data = try Self.makeConnection(settings.host, UInt16(numbers[4]) << 8 | UInt16(numbers[5]))
        try await start(data)
        return data
    }

    // MARK: sockets

    private static func makeConnection(_ host: String, _ port: UInt16) throws -> NWConnection {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw FTPError(message: "Invalid port.") }
        return NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
    }

    private func start(_ connection: NWConnection) async throws {
        let queue = self.queue
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case let .waiting(error), let .failed(error):
                    once.run {
                        connection.cancel()
                        continuation.resume(throwing: FTPError(message: "Couldn't connect: \(error.localizedDescription)"))
                    }
                case .cancelled:
                    once.run { continuation.resume(throwing: FTPError(message: "Connection cancelled.")) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 6) {
                once.run {
                    connection.cancel()
                    continuation.resume(throwing: FTPError(message: "Timed out connecting."))
                }
            }
        }
    }

    /// Returns the next chunk, and whether the other side has finished sending.
    private func receive(_ connection: NWConnection) async throws -> (Data, Bool) {
        let watchdog = DispatchWorkItem { @Sendable in connection.cancel() }    // don't hang forever
        queue.asyncAfter(deadline: .now() + 20, execute: watchdog)
        defer { watchdog.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error, data?.isEmpty ?? true {
                    continuation.resume(throwing: FTPError(message: "Connection lost: \(error.localizedDescription)"))
                } else {
                    continuation.resume(returning: (data ?? Data(), isComplete))
                }
            }
        }
    }

    private func send(_ connection: NWConnection, _ data: Data?, last: Bool = false) async throws {
        let watchdog = DispatchWorkItem { @Sendable in connection.cancel() }
        queue.asyncAfter(deadline: .now() + 30, execute: watchdog)
        defer { watchdog.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, contentContext: last ? .finalMessage : .defaultMessage,
                            isComplete: last, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: FTPError(message: "Send failed: \(error.localizedDescription)"))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    // MARK: listings

    /// Reads Unix-style `LIST` output:
    /// `drwxr-xr-x 2 0 0 4096 Jan 01 12:00 folder name`
    nonisolated static func parseListing(_ text: String) -> [FTPEntry] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> FTPEntry? in
            var rest = Substring(line)
            var fields: [Substring] = []
            while fields.count < 8 {
                rest = rest.drop { $0 == " " }
                let field = rest.prefix { $0 != " " }
                guard !field.isEmpty else { return nil }
                fields.append(field)
                rest = rest.dropFirst(field.count)
            }
            var name = String(rest.dropFirst())         // the name may contain spaces
            let type = fields[0].first
            if type == "l", let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
            return FTPEntry(name: name, isFolder: type == "d" || type == "l", size: Int64(fields[4]) ?? 0,
                            permissions: String(fields[0]), changed: fields[5...7].joined(separator: " "))
        }
        .sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

/// Makes sure a continuation is only resumed once.
private nonisolated final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}
