import Combine
import SwiftUI

/// The three preset fan modes. A lower target makes the fan work harder.
enum FanMode: String, CaseIterable, Identifiable {
    case eco, normal, ultraCool

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eco: "Eco"
        case .normal: "Normal"
        case .ultraCool: "Ultra Cool"
        }
    }

    var temperature: Int {
        switch self {
        case .eco: 80
        case .normal: 70
        case .ultraCool: 60
        }
    }

    var detail: String {
        switch self {
        case .eco: "Quietest"
        case .normal: "Balanced"
        case .ultraCool: "Coolest, loud"
        }
    }

    var symbol: String {
        switch self {
        case .eco: "leaf.fill"
        case .normal: "fan.fill"
        case .ultraCool: "snowflake"
        }
    }

    var color: Color {
        switch self {
        case .eco: Color(hex: 0x4CE07A)
        case .normal: .hackCyan
        case .ultraCool: Color(hex: 0x9CF2FF)
        }
    }
}

/// State behind the Fan Control screen: live readings, changes and backups.
@MainActor
final class FanController: ObservableObject {
    enum Phase: Equatable {
        case noConsole          // no PS5 selected
        case checking
        case offline            // selected, but not answering
        case helperOff          // the PS5 is there but PS5 Upload isn't running
        case accessOff          // PS5 Upload is running but won't talk to other devices
        case ready              // live readings
        case failed(String)
    }

    struct Notice: Equatable {
        let text: String
        let isProblem: Bool
    }

    @Published private(set) var phase: Phase = .checking
    @Published private(set) var history: [FanReading] = []      // oldest first
    @Published private(set) var original: FanSetting?           // how it was before the app
    @Published private(set) var previous: FanSetting?           // how it was before the last change
    @Published private(set) var backupCount = 0
    @Published private(set) var ftpOff = false                  // no FTP means no backups, so no changes
    @Published private(set) var backupError: String?
    @Published private(set) var step: String?                   // set while working
    @Published private(set) var notice: Notice?
    @Published private(set) var stale = false                  // the last read missed; showing the one before

    var reading: FanReading? { history.last }
    var busy: Bool { step != nil }
    var canChange: Bool { phase == .ready && !stale && original != nil && !ftpOff && backupError == nil && !busy }

    private static let helperPort: UInt16 = 9120        // PS5 Upload's main port
    private var settings = FTPSettings(host: "", port: 2121, username: "anonymous", password: "")
    private var polling = false
    private var misses = 0                  // readings missed in a row
    private static let patience = 3         // about 15 seconds before the screen gives up

    private var web: FanWeb { FanWeb(host: settings.host) }
    private var store: FanStore { FanStore(ftp: settings) }

    // MARK: looking

    /// Called when the screen opens or Refresh is tapped.
    func connect(_ new: FTPSettings) async {
        guard !busy else { return }
        if new.host != settings.host {              // a different PS5: forget the old one
            history = []
            original = nil
            previous = nil
            backupCount = 0
            ftpOff = false
            backupError = nil
            notice = nil
            stale = false
            misses = 0
            phase = .checking
        }
        settings = new
        await look()
        if phase == .ready { await loadBackups() }
    }

    /// Called every few seconds while the screen is open.
    func poll(_ new: FTPSettings) async {
        guard !busy else { return }
        if new.host != settings.host { return await connect(new) }
        let wasReady = phase == .ready
        await look()
        // Fetch the backups when the PS5 comes back, or once FTP gets started.
        if phase == .ready && (!wasReady || ftpOff || backupError != nil) { await loadBackups() }
    }

    /// Takes one reading, or works out why it can't.
    private func look() async {
        guard !settings.host.isEmpty else {
            phase = .noConsole
            return
        }
        guard !polling else { return }
        polling = true
        defer { polling = false }
        let host = settings.host

        // Ask straight away: the quickest way to know is to try.
        var next = Phase.ready
        var fresh: FanReading?
        do {
            fresh = try await web.read()
        } catch {
            // Only now work out why, so a working connection isn't poked at twice.
            switch await ConsoleLink.probe(host, port: FanWeb.defaultPort, timeout: 3) {
            case .open: next = .failed(error.localizedDescription)
            case .refused:
                switch await ConsoleLink.probe(host, port: Self.helperPort, timeout: 2) {
                case .open: next = .accessOff
                case .refused: next = .helperOff
                case .noAnswer: next = .offline
                }
            case .noAnswer: next = .offline
            }
        }
        guard host == settings.host else { return }

        if let fresh {
            misses = 0
            stale = false
            add(fresh)
            phase = .ready
            return
        }
        // A missed reading on a working screen is usually a blink. Keep the last
        // reading up, marked as old, and only give up if it keeps happening.
        misses += 1
        if phase == .ready, misses < Self.patience {
            stale = true
            return
        }
        stale = false
        if notice?.isProblem == false { notice = nil }
        phase = next
    }

    private func add(_ reading: FanReading) {
        history.append(reading)
        if history.count > 120 { history.removeFirst(history.count - 120) }     // about 10 minutes
    }

    private func loadBackups() async {
        let host = settings.host
        guard case .open = await ConsoleLink.probe(host, port: settings.port, timeout: 2) else {
            ftpOff = true
            return
        }
        ftpOff = false
        do {
            try await store.keepOriginal()
            let snapshot = try await store.read()
            guard host == settings.host else { return }
            original = snapshot.original.map { FanSetting($0) }
            previous = snapshot.previous.map { FanSetting($0) }
            backupCount = snapshot.copies.count
            backupError = nil
        } catch {
            backupError = error.localizedDescription
        }
    }

    // MARK: changing

    func setTarget(_ celsius: Int) { change(to: .temperature(celsius)) }

    func restoreOriginal() {
        if let original { change(to: original) }
    }

    func undo() {
        if let previous { change(to: previous) }
    }

    /// Backup first, then ask PS5 Upload, then check that it took.
    private func change(to wanted: FanSetting) {
        guard canChange else { return }
        if case let .temperature(celsius) = wanted, let stock = reading?.stock, celsius > stock {
            notice = Notice(text: "\(celsius) °C is hotter than your PS5's own limit of \(stock) °C.", isProblem: true)
            return
        }
        step = "Backing up the fan file…"
        notice = nil
        let store = store
        let web = web
        Task {
            var result: Notice
            do {
                try await store.backUp()
            } catch {
                finish(Notice(text: "Couldn't make a backup, so nothing was changed. Check that FTP is running.",
                              isProblem: true))
                return await loadBackups()
            }
            do {
                step = "Telling PS5 Upload…"
                switch wanted {
                case let .temperature(celsius):
                    var now = try await web.setTarget(celsius)
                    step = "Checking it took…"
                    // PS5 Upload caches readings for a second, so give it a moment.
                    for _ in 0..<3 where now.target != celsius {
                        try await Task.sleep(for: .seconds(1.5))
                        now = try await web.read()
                    }
                    add(now)
                    // A failed check here mustn't read as a failed change.
                    let saved = (try? await store.read()).map { FanSetting($0.target) }
                    if now.target != celsius {
                        result = Notice(text: "PS5 Upload accepted it, but the fan still reports \(now.target.map(String.init) ?? "?") °C. Use Undo.",
                                        isProblem: true)
                    } else if saved != wanted {
                        result = Notice(text: "The fan is set to \(celsius) °C, but the app couldn't confirm it was saved for after a restart.",
                                        isProblem: true)
                    } else {
                        result = Notice(text: "Confirmed: your PS5's fan now aims for \(celsius) °C. Backup saved first.",
                                        isProblem: false)
                    }
                case .consoleDefault:
                    add(try await web.useConsoleDefault())
                    result = Notice(text: "Your PS5 is back in charge of its own fan.", isProblem: false)
                }
            } catch {
                result = Notice(text: "\(error.localizedDescription) Your backup is safe.", isProblem: true)
            }
            finish(result)
            await loadBackups()
        }
    }

    private func finish(_ result: Notice) {
        step = nil
        notice = result
        if result.isProblem { Haptics.error() } else { Haptics.success() }
    }

    /// Sends the bundled FTP server, which is needed for backups.
    func startFTP() {
        guard !busy, let url = Bundle.main.url(forResource: "ftpsrv-ps5", withExtension: "elf"),
              let data = try? Data(contentsOf: url) else { return }
        step = "Starting FTP on your PS5…"
        notice = nil
        let target = settings
        Task {
            if await ELFSender.send(data, to: target.host, port: Ghostpad.loaderPort) {
                for _ in 0..<10 {
                    try? await Task.sleep(for: .seconds(1))
                    if case .open = await ConsoleLink.probe(target.host, port: target.port, timeout: 1) { break }
                }
            } else {
                notice = Notice(text: "Couldn't send it. Start the ELF loader on the PS5 first (port 9021).",
                                isProblem: true)
            }
            step = nil
            await loadBackups()
        }
    }
}
