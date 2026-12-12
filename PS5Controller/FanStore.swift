import Foundation

/// What a fan file on the PS5 says.
nonisolated enum FanSetting: Equatable, Sendable {
    case temperature(Int)       // the fan aims to hold the console at this many °C
    case consoleDefault         // no custom target: the PS5 decides

    /// PS5 Upload accepts "v2 <°C>" in this range and ignores anything else.
    static let range = 45...85

    init(_ file: Data?) {
        let words = String(decoding: file ?? Data(), as: UTF8.self).split(whereSeparator: \.isWhitespace)
        if words.count >= 2, words[0] == "v2", let value = Int(words[1]), Self.range.contains(value) {
            self = .temperature(value)
        } else {
            self = .consoleDefault
        }
    }
}

/// Backups of PS5 Upload's fan file (`/data/ps5upload/fan_threshold.conf`), made over
/// FTP before anything changes it. This never edits the fan file itself.
nonisolated struct FanStore: Sendable {
    static let folder = "/data/ps5upload"
    static let targetName = "fan_threshold.conf"
    /// How the file was the very first time. Written once, never overwritten.
    static let originalName = "fan_threshold.conf.ps5controller-backup"
    /// A dated copy is added before every change.
    static let copyPrefix = "fan_threshold.conf.before-"
    /// What a backup holds when there was no fan file.
    static let noFile = Data("none\n".utf8)

    var ftp: FTPSettings

    struct Snapshot: Sendable {
        var folderExists = false
        var target: Data?           // nil = no file
        var original: Data?         // nil = not backed up yet
        var copies: [String] = []   // dated backups, oldest first
        var previous: Data?         // the newest dated backup
    }

    func read() async throws -> Snapshot {
        try await session { try await Self.snapshot($0) }
    }

    /// Makes the one-time original backup if there isn't one yet.
    func keepOriginal() async throws {
        try await session { client in
            let now = try await Self.snapshot(client)
            guard now.original == nil else { return }
            if !now.folderExists { try await client.makeFolder(Self.folder) }
            try await Self.write(now.target ?? Self.noFile, to: Self.originalName, using: client)
        }
    }

    /// Call before every change: saves a new dated copy of the file as it is right now
    /// (and the original, the first time). Each is read back to make sure it saved.
    @discardableResult
    func backUp(at date: Date = Date()) async throws -> String {
        try await keepOriginal()
        return try await session { client in
            let current = try await Self.snapshot(client).target ?? Self.noFile
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let name = Self.copyPrefix + formatter.string(from: date)
            try await Self.write(current, to: name, using: client)
            return name
        }
    }

    static func path(_ name: String) -> String { folder + "/" + name }

    private static func snapshot(_ client: FTPClient) async throws -> Snapshot {
        var result = Snapshot()
        // Look before reading, so a network error is never mistaken for "no file".
        guard try await client.list("/data").contains(where: { $0.name == "ps5upload" && $0.isFolder }) else {
            return result
        }
        result.folderExists = true
        let names = Set(try await client.list(folder).map(\.name))

        func contents(_ name: String) async throws -> Data? {
            guard names.contains(name) else { return nil }
            let (data, complete) = try await client.read(path(name), limit: 4096)
            guard complete else { throw FTPError(message: "\(name) is much bigger than expected.") }
            return data
        }
        result.target = try await contents(targetName)
        result.original = try await contents(originalName)
        result.copies = names.filter { $0.hasPrefix(copyPrefix) && !$0.hasSuffix("-new") }.sorted()
        if let newest = result.copies.last { result.previous = try await contents(newest) }
        return result
    }

    /// Writes beside the file, swaps it into place, then reads it back to be sure.
    private static func write(_ contents: Data, to name: String, using client: FTPClient) async throws {
        let local = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try contents.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        let staging = path(name + ".ps5controller-new")
        try await client.upload(local, to: staging, progress: { _ in })
        try await client.rename(staging, to: path(name))
        let (saved, _) = try await client.read(path(name), limit: 4096)
        guard saved == contents else { throw FTPError(message: "The PS5 didn't save \(name) correctly.") }
    }

    private func session<T>(_ work: (FTPClient) async throws -> T) async throws -> T {
        let client = try FTPClient(ftp)
        defer { client.close() }
        try await client.logIn()
        return try await work(client)
    }
}
