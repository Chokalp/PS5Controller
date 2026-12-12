import Combine
import Foundation
import Security

/// A file or folder on the PS5, together with where it is.
nonisolated struct FTPItem: Identifiable, Hashable, Sendable {
    let entry: FTPEntry
    let path: String
    var id: String { path }
    var name: String { entry.name }
    var parent: String { (path as NSString).deletingLastPathComponent }

    /// Top-level folders and mounted drives can't be deleted, renamed or moved from here.
    var isProtected: Bool { parent == "/" || parent == "/mnt" || path.hasPrefix("/dev/") }

    /// Inside the console's own software, where a wrong change can stop it booting.
    var isSystem: Bool {
        ["adm", "dev", "preinst", "preinst2", "system", "system_data", "system_ex",
         "original_system_data", "original_user"]
            .contains { path == "/\($0)" || path.hasPrefix("/\($0)/") }
    }
}

/// State behind the FTP screen: settings, starting the server, browsing and file actions.
@MainActor
final class FTPBrowser: ObservableObject {
    enum Phase: Equatable {
        case needsHost          // no PS5 selected and no IP typed in
        case checking
        case notRunning         // the PS5 is there but nothing is listening on the FTP port
        case starting           // ftp-server.elf sent, waiting for it to come up
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .checking
    @Published private(set) var host = ""
    @Published private(set) var path = "/"
    @Published private(set) var entries: [FTPEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var transferName: String?       // set while something is running
    @Published private(set) var transferDetail = ""         // the file being worked on
    @Published private(set) var transferred: Int64 = 0
    @Published private(set) var transferTotal: Int64 = 0    // 0 when the size isn't known
    @Published private(set) var clipboard: Clipboard?
    @Published var notice: String?                          // something to tell the user
    @Published var downloaded: URL?                         // finished download, waiting to be saved

    // Settings. The IP follows the selected PS5 unless one is typed in here.
    @Published private(set) var port = UserDefaults.standard.object(forKey: "ftpPort") as? Int ?? 2121
    @Published private(set) var username = UserDefaults.standard.string(forKey: "ftpUsername") ?? "anonymous"
    @Published private(set) var password = PasswordStore.read()
    private var customHost = ""
    private var selectedPS5 = ""

    private var transferTask: Task<Void, Never>?

    /// Something picked with Copy or Move, waiting to be pasted.
    struct Clipboard: Equatable {
        let item: FTPItem
        let isMove: Bool
    }

    // MARK: connecting

    /// Called when the screen opens: checks whether an FTP server is running.
    func connect(selectedIP: String) async {
        if selectedIP != selectedPS5 {          // a different PS5 was chosen: start fresh
            selectedPS5 = selectedIP
            customHost = ""
            path = "/"
            clipboard = nil
        }
        host = customHost.isEmpty ? selectedIP : customHost
        entries = []
        notice = nil
        guard !host.isEmpty, let port = UInt16(exactly: port) else {
            phase = .needsHost
            return
        }
        phase = .checking
        let target = host
        let result = await ConsoleLink.probe(target, port: port, timeout: 3)
        guard target == host, !Task.isCancelled else { return }
        switch result {
        case .open: await load(path)
        case .refused: phase = .notRunning
        case .noAnswer: phase = .failed("No answer from \(target). Check the PS5 is on and the IP is right.")
        }
    }

    func saveSettings(host newHost: String, port newPort: Int, username newUser: String, password newPassword: String) {
        let typed = newHost.trimmingCharacters(in: .whitespaces)
        customHost = typed == selectedPS5 ? "" : typed
        port = newPort
        username = newUser.isEmpty ? "anonymous" : newUser
        password = newPassword
        path = "/"
        clipboard = nil
        UserDefaults.standard.set(port, forKey: "ftpPort")
        UserDefaults.standard.set(username, forKey: "ftpUsername")
        PasswordStore.save(password)
    }

    // MARK: ftp-server.elf

    private var importedPayload: URL { URL.applicationSupportDirectory.appending(path: "ftp-server.elf") }

    /// A file the user chose, or else one built into the app (from the extras folder).
    private var payloadURL: URL? {
        if FileManager.default.fileExists(atPath: importedPayload.path(percentEncoded: false)) { return importedPayload }
        return ["ftp-server", "ftpsrv-ps5"].lazy
            .compactMap { Bundle.main.url(forResource: $0, withExtension: "elf") }
            .first
    }

    var hasPayload: Bool { payloadURL != nil }
    var payloadName: String { payloadURL?.lastPathComponent ?? "ftp-server.elf" }

    /// Keeps a copy of the chosen ftp-server.elf so it only has to be picked once.
    func importPayload(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.starts(with: [0x7F, 0x45, 0x4C, 0x46]) else {
            notice = "\(url.lastPathComponent) isn't an ELF file."
            return false
        }
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            try data.write(to: importedPayload, options: .atomic)
            objectWillChange.send()
            return true
        } catch {
            notice = "Couldn't save the file: \(error.localizedDescription)"
            return false
        }
    }

    /// Sends ftp-server.elf to the PS5's ELF loader, then waits for the FTP port to open.
    func startServer(using link: ConsoleLink) async {
        guard let url = payloadURL, let data = try? Data(contentsOf: url), let port = UInt16(exactly: port) else {
            notice = "Choose your ftp-server.elf first."
            return
        }
        let target = host
        notice = nil
        phase = .starting
        let result = await link.uploadELF(data: data, to: target)
        guard result.ok else {
            phase = .notRunning
            notice = "Couldn't send it. Start the ELF loader on the PS5 first (port 9021)."
            return
        }
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            if await ConsoleLink.probe(target, port: port, timeout: 1) == .open {
                await load("/")
                return
            }
        }
        phase = .notRunning
        notice = "Sent, but nothing is listening on port \(port). Check the port in Settings."
    }

    // MARK: browsing

    func load(_ folder: String) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let list = try await withClient { try await $0.list(folder) }
            path = folder
            entries = list
            phase = .ready
            notice = nil
        } catch {
            if phase == .ready {
                notice = "Couldn't open \(folder). \(error.localizedDescription)"
            } else {
                path = "/"
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func item(_ entry: FTPEntry) -> FTPItem {
        FTPItem(entry: entry, path: FTPClient.join(path, entry.name))
    }

    func goUp() async {
        guard path != "/" else { return }
        await load((path as NSString).deletingLastPathComponent)
    }

    // MARK: transfers

    func download(_ item: FTPItem) {
        let destination = Self.temporaryFile(named: item.name)
        run("Downloading \(item.name)", total: item.entry.size, reloads: false) { browser, client, report in
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try await client.download(item.path, to: destination, progress: report.bytes)
            browser.downloaded = destination
        }
    }

    func upload(_ url: URL) {
        let remote = FTPClient.join(path, url.lastPathComponent)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        run("Uploading \(url.lastPathComponent)", total: Int64(size), success: "Uploaded.") { _, client, report in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            try await client.upload(url, to: remote, progress: report.bytes)
        }
    }

    func cancelTransfer() { transferTask?.cancel() }

    // MARK: file actions

    func makeFolder(named name: String) {
        guard check(name) else { return }
        let target = FTPClient.join(path, name)
        run("Creating \(name)", success: "Folder created.") { _, client, _ in
            try await client.makeFolder(target)
        }
    }

    func rename(_ item: FTPItem, to name: String) {
        guard !item.isProtected, name != item.name, check(name) else { return }
        run("Renaming \(item.name)", success: "Renamed to \(name).") { browser, client, _ in
            // The server would silently overwrite, so look first.
            let taken = try await client.list(item.parent).contains {
                $0.name != item.name && $0.name.caseInsensitiveCompare(name) == .orderedSame
            }
            guard !taken else { throw FTPError(message: "\(name) already exists.") }
            try await client.rename(item.path, to: FTPClient.join(item.parent, name))
            browser.forget(item)
        }
    }

    func delete(_ item: FTPItem) {
        guard !item.isProtected else { return }
        run("Deleting \(item.name)", success: "Deleted \(item.name).") { browser, client, report in
            if item.entry.isFolder {
                try await client.deleteFolder(item.path, report: report.detail)
            } else {
                try await client.deleteFile(item.path)
            }
            browser.forget(item)
        }
    }

    func duplicate(_ item: FTPItem) { copy(item, into: item.parent) }

    func hold(_ item: FTPItem, toMove: Bool) {
        clipboard = Clipboard(item: item, isMove: toMove)
        notice = nil
    }

    func clearClipboard() { clipboard = nil }

    /// Copies or moves the held item into the folder on screen.
    func paste() {
        guard let held = clipboard else { return }
        let item = held.item
        let folder = path
        if item.entry.isFolder && (folder == item.path || folder.hasPrefix(item.path + "/")) {
            notice = "A folder can't go inside itself."
        } else if !held.isMove {
            copy(item, into: folder)
        } else if folder == item.parent {
            notice = "\(item.name) is already in this folder."
        } else {
            run("Moving \(item.name)", success: "Moved \(item.name).") { browser, client, _ in
                let taken = try await client.list(folder).contains {
                    $0.name.caseInsensitiveCompare(item.name) == .orderedSame
                }
                guard !taken else { throw FTPError(message: "\(item.name) already exists there.") }
                do {
                    try await client.rename(item.path, to: FTPClient.join(folder, item.name))
                } catch let error as FTPError where error.message.localizedCaseInsensitiveContains("cross-device") {
                    throw FTPError(message: "Can't move between drives. Use Copy, then delete the original.")
                }
                browser.clipboard = nil
            }
        }
    }

    private func copy(_ item: FTPItem, into folder: String) {
        run("Copying \(item.name)", success: "Copied \(item.name).") { _, client, report in
            let existing = try await client.list(folder).map(\.name)
            let name = Self.freeName(for: item.name, isFolder: item.entry.isFolder, among: existing)
            try await client.copy(item.path, isFolder: item.entry.isFolder,
                                  to: FTPClient.join(folder, name),
                                  report: report.detail, progress: report.bytes)
        }
    }

    /// "game.elf" → "game copy.elf" → "game copy 2.elf"
    static func freeName(for name: String, isFolder: Bool, among existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        let ext = isFolder ? "" : (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var candidate = "\(base) copy\(suffix)"
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) copy \(number)\(suffix)"
            number += 1
        }
        return candidate
    }

    // MARK: looking inside

    func preview(_ item: FTPItem, limit: Int) async throws -> (data: Data, complete: Bool) {
        try await withClient { try await $0.read(item.path, limit: limit) }
    }

    /// Downloads a whole file to a temporary spot so it can be shown.
    func fetch(_ item: FTPItem) async throws -> URL {
        let destination = Self.temporaryFile(named: item.name)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try await withClient { try await $0.download(item.path, to: destination, progress: { _ in }) }
        return destination
    }

    func contents(of item: FTPItem) async throws -> [FTPEntry] {
        try await withClient { try await $0.list(item.path) }
    }

    // MARK: helpers

    private struct Report {
        let detail: @Sendable (String) -> Void
        let bytes: @Sendable (Int64) -> Void
    }

    /// Runs one action with the progress banner up, then refreshes the folder.
    private func run(_ title: String, total: Int64 = 0, success: String? = nil, reloads: Bool = true,
                     _ work: @escaping @MainActor (FTPBrowser, FTPClient, Report) async throws -> Void) {
        guard transferName == nil else { return }
        transferName = title
        transferDetail = ""
        transferred = 0
        transferTotal = total
        notice = nil
        let report = Report(
            detail: { [weak self] text in Task { @MainActor [weak self] in self?.transferDetail = text } },
            bytes: { [weak self] count in Task { @MainActor [weak self] in self?.transferred = count } })
        transferTask = Task {
            var message = success
            do {
                try await withClient { try await work(self, $0, report) }
            } catch {
                message = Task.isCancelled ? "Cancelled. Some of it may already be done."
                                           : "\(title) failed. \(error.localizedDescription)"
            }
            if reloads { await load(path) }
            transferName = nil
            if let message { notice = message }
        }
    }

    /// Drops the clipboard if it pointed at something that was renamed or deleted.
    private func forget(_ item: FTPItem) {
        guard let held = clipboard?.item.path else { return }
        if held == item.path || held.hasPrefix(item.path + "/") { clipboard = nil }
    }

    private func check(_ name: String) -> Bool {
        let bad = name.trimmingCharacters(in: .whitespaces).isEmpty || name == "." || name == ".."
            || name.contains("/") || name.contains(where: \.isNewline)
        if bad { notice = "That name isn't allowed." }
        return !bad
    }

    /// Never lets a name from the server choose where a file lands on the phone.
    private static func temporaryFile(named name: String) -> URL {
        var safe = (name as NSString).lastPathComponent
        if safe.isEmpty || safe == "." || safe == ".." || safe == "/" { safe = "download" }
        return FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: safe)
    }

    /// Connects, logs in, does one thing, disconnects.
    private func withClient<T>(_ work: (FTPClient) async throws -> T) async throws -> T {
        guard let port = UInt16(exactly: port) else { throw FTPError(message: "Invalid port.") }
        let client = try FTPClient(FTPSettings(host: host, port: port, username: username, password: password))
        defer { client.close() }
        try await client.logIn()
        return try await work(client)
    }
}

/// The FTP password lives in the Keychain, not in plain settings.
private enum PasswordStore {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.mrcreatorsolutions.PS5Controller.ftp",
         kSecAttrAccount as String: "password"]
    }

    static func read() -> String {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ password: String) {
        SecItemDelete(query as CFDictionary)
        guard !password.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
