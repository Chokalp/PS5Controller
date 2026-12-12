import Combine
import Foundation
import UIKit

/// One element of the autoloader queue: an ELF file to send, or a pause. A file is copied
/// into the app, so the queue still works next launch even if the original moves.
struct AutoloadItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case file, pause }

    var id = UUID()
    var kind: Kind = .file
    var name = ""
    /// How long a pause lasts.
    var seconds = 5
    /// The old per-file wait. Only read from older saved queues, then turned into pauses.
    var delay: Int?

    static let longestPause = 3600

    var storedFileName: String { "\(id.uuidString).elf" }

    init(name: String) { self.name = name }
    init(pause seconds: Int) {
        kind = .pause
        self.seconds = seconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .file
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        seconds = try values.decodeIfPresent(Int.self, forKey: .seconds) ?? 5
        delay = try values.decodeIfPresent(Int.self, forKey: .delay)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(kind, forKey: .kind)
        try values.encode(name, forKey: .name)
        try values.encode(seconds, forKey: .seconds)
    }

    private enum CodingKeys: String, CodingKey { case id, kind, name, seconds, delay }
}

/// Keeps the ordered list of ELF files and sends them to the PS5 one after another.
@MainActor
final class Autoloader: ObservableObject {
    enum Step: Equatable {
        case sending
        case waiting(Int)       // seconds left before the next file
        case sent
        case failed
    }

    @Published private(set) var items: [AutoloadItem] = []
    @Published private(set) var steps: [UUID: Step] = [:]
    @Published private(set) var isRunning = false
    @Published private(set) var message: String?

    private let folder = URL.applicationSupportDirectory.appending(path: "Autoload", directoryHint: .isDirectory)
    private var listURL: URL { folder.appending(path: "queue.json") }
    private var runTask: Task<Void, Never>?

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: listURL),
           let saved = try? JSONDecoder().decode([AutoloadItem].self, from: data) {
            items = Self.migrated(saved)
            if items != saved { save() }
        }
    }

    /// Older queues kept a wait inside each file. Make each one its own pause, so the
    /// run takes just as long as before.
    private static func migrated(_ saved: [AutoloadItem]) -> [AutoloadItem] {
        guard saved.contains(where: { $0.delay != nil }) else { return saved }
        var result: [AutoloadItem] = []
        for (index, var item) in saved.enumerated() {
            let wait = item.delay ?? 0
            item.delay = nil
            result.append(item)
            if item.kind == .file, wait > 0, index < saved.count - 1 {
                result.append(AutoloadItem(pause: wait))
            }
        }
        return result
    }

    // MARK: editing the queue

    /// Copies the picked files into the app and adds them to the end of the queue.
    func add(_ urls: [URL]) {
        guard !isRunning else { return }
        var unreadable: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let item = AutoloadItem(name: url.lastPathComponent)
            do {
                let data = try Data(contentsOf: url)
                try data.write(to: fileURL(for: item), options: .atomic)
                items.append(item)
            } catch {
                unreadable.append(url.lastPathComponent)
            }
        }
        steps = [:]
        message = unreadable.isEmpty ? nil : "Couldn't add: \(unreadable.joined(separator: ", "))"
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        guard !isRunning else { return }
        // Same behaviour as SwiftUI's Array.move(fromOffsets:toOffset:).
        let moving = source.map { items[$0] }
        let insertAt = destination - source.filter { $0 < destination }.count
        for index in source.reversed() { items.remove(at: index) }
        items.insert(contentsOf: moving, at: insertAt)
        steps = [:]
        message = nil
        save()
    }

    func remove(at offsets: IndexSet) {
        guard !isRunning else { return }
        for index in offsets.reversed() {
            try? FileManager.default.removeItem(at: fileURL(for: items[index]))
            items.remove(at: index)
        }
        steps = [:]
        message = nil
        save()
    }

    /// Adds a pause at the very start or the end. Drag it to wherever you want it.
    func addPause(atStart: Bool) {
        guard !isRunning else { return }
        let pause = AutoloadItem(pause: 5)
        if atStart { items.insert(pause, at: 0) } else { items.append(pause) }
        steps = [:]
        message = nil
        save()
    }

    /// Sets how long a pause lasts, from 0 seconds to an hour.
    func setSeconds(_ seconds: Int, for id: UUID) {
        guard !isRunning, let index = items.firstIndex(where: { $0.id == id }), items[index].kind == .pause else { return }
        items[index].seconds = min(max(seconds, 0), AutoloadItem.longestPause)
        save()
    }

    var fileCount: Int { items.filter { $0.kind == .file }.count }

    func report(_ text: String) { message = text }

    // MARK: running

    /// Sends every file in order. Stops at the first one that fails.
    func run(using link: ConsoleLink) {
        guard !isRunning, fileCount > 0 else { return }
        isRunning = true
        steps = [:]
        message = nil
        UIApplication.shared.isIdleTimerDisabled = true     // don't let the phone sleep mid-run

        let queue = items
        runTask = Task {
            defer {
                isRunning = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
            for (index, item) in queue.enumerated() {
                if Task.isCancelled { break }

                if item.kind == .pause {
                    // A pause after the last file would only hold up "Done".
                    guard queue[(index + 1)...].contains(where: { $0.kind == .file }) else {
                        steps[item.id] = .sent
                        continue
                    }
                    for remaining in stride(from: item.seconds, to: 0, by: -1) {
                        if Task.isCancelled { break }
                        steps[item.id] = .waiting(remaining)
                        try? await Task.sleep(for: .seconds(1))
                    }
                    if !Task.isCancelled { steps[item.id] = .sent }
                    continue
                }

                steps[item.id] = .sending

                guard let data = try? Data(contentsOf: fileURL(for: item)) else {
                    fail(item, "\(item.name) is missing. Remove it and add it again.")
                    return
                }
                let result = await link.uploadELF(data: data)
                guard result.ok else {
                    var reason = "Stopped at \(item.name): \(result.error ?? "send failed")"
                    if item.name.lowercased().hasPrefix("elfldr") {
                        reason += " (elfldr is the loader itself, so it has to be started on the PS5. You can remove it from this list.)"
                    }
                    fail(item, reason)
                    return
                }
                steps[item.id] = .sent
            }

            if Task.isCancelled {
                message = "Stopped."
            } else {
                let sent = queue.filter { $0.kind == .file }.count
                message = "Done. Sent \(sent) file\(sent == 1 ? "" : "s")."
                Haptics.success()
            }
        }
    }

    /// Cancels the run. A file that's already being sent will finish.
    func stop() { runTask?.cancel() }

    // MARK: storage

    private func fail(_ item: AutoloadItem, _ text: String) {
        steps[item.id] = .failed
        message = text
        Haptics.error()
    }

    private func fileURL(for item: AutoloadItem) -> URL {
        folder.appending(path: item.storedFileName)
    }

    private func save() {
        do {
            try JSONEncoder().encode(items).write(to: listURL, options: .atomic)
        } catch {
            message = "Couldn't save the list: \(error.localizedDescription)"
        }
    }
}
