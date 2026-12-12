import Combine
import Foundation
import Network

/// Links the phone to a jailbroken PS5 over Wi-Fi.
///
/// The app never picks a PS5 by itself. The user scans the network (or types an
/// address) and chooses one; only then does anything connect:
///  1. Checking that PS5's ELF loader (port 9021), used to send ELF payloads.
///  2. Listening for `ps5-client.elf` (bundled as the Remote payload) to connect back
///     to this iPhone on port 8471 and stream controller frames to it. Connections
///     from any other address are refused.
@MainActor
final class ConsoleLink: ObservableObject {
    enum LinkState: Equatable {
        case idle                   // no PS5 chosen, or the app is in the background
        case connecting             // listening on 8471, waiting for the chosen PS5 to connect
        case connected
        case loaderOnly             // chosen PS5's ELF loader is up, remote payload not connected yet
        case failed(String)
    }

    struct RunResult {
        let ok: Bool
        let error: String?
    }

    @Published private(set) var state: LinkState = .idle
    @Published private(set) var busy = false
    @Published private(set) var consoleName: String?

    /// The PS5 the user chose. Empty until they pick one; not remembered after the app quits.
    @Published private(set) var consoleIP = ""

    /// Network scan: progress in percent (nil when not scanning) and what it has found.
    @Published private(set) var scanProgress: Int?
    @Published private(set) var foundDevices: [DetectedDevice] = []
    @Published private(set) var hasScanned = false
    @Published private(set) var scanError: String?

    var isLinked: Bool { state == .connected }
    var hasClientPayload: Bool { Bundle.main.url(forResource: Ghostpad.payloadName, withExtension: "elf") != nil }
    var myIP: String? { Self.wifiIPv4() }

    /// Short text for the main menu's "PS5: …" status line.
    var statusText: String {
        switch state {
        case .idle: return consoleIP.isEmpty ? "No PS5 selected" : "Disconnected"
        case .connecting: return "Waiting for PS5"
        case .connected: return "Connected"
        case .loaderOnly: return "Found"
        case .failed: return "Disconnected"
        }
    }

    private var listener: NWListener?
    private var connection: NWConnection?
    private var restartTask: Task<Void, Never>?
    private var inbound = Data()
    private let queue = DispatchQueue(label: "ps5controller.link")
    private let sender = PadSender()

    init() {
        sender.onError = { [weak self] in
            Task { @MainActor in self?.lostPS5() }
        }
    }

    // MARK: lifecycle

    /// Called when the app opens or comes back to the foreground. Does nothing until
    /// the user has chosen a PS5: no automatic scanning.
    func start() {
        guard !consoleIP.isEmpty else { return }
        startListener()
        Task { await checkLoader() }
    }

    /// Called when the app goes to the background: removes the virtual controller cleanly.
    func stop() {
        restartTask?.cancel()
        sender.detach(sayGoodbye: isLinked)     // removes the controller on the PS5
        connection?.stateUpdateHandler = nil
        connection = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        state = .idle
    }

    /// The user picked a PS5 (from the scan list, or by typing its address).
    func select(_ address: String) {
        let ip = address.trimmingCharacters(in: .whitespaces)
        guard !ip.isEmpty else { return }
        if ip != consoleIP {
            sender.detach(sayGoodbye: isLinked)     // removes the controller from the old PS5
            connection?.stateUpdateHandler = nil
            connection = nil
            consoleName = nil
            consoleIP = ip
            state = .connecting
        }
        if listener == nil { startListener() }
        Task { await checkLoader() }
    }

    // MARK: listening for the PS5 (Remote payload connecting back)

    private func startListener() {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: Ghostpad.listenPort) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true          // send each small frame immediately
        }
        do {
            let newListener = try NWListener(using: params, on: port)
            newListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in self?.accept(conn) }
            }
            newListener.stateUpdateHandler = { [weak self] newState in
                Task { @MainActor in self?.listenerChanged(newState) }
            }
            listener = newListener
            newListener.start(queue: queue)
            if !isLinked, state != .loaderOnly { state = .connecting }
        } catch {
            state = .failed("Can't listen on port \(Ghostpad.listenPort): \(error.localizedDescription)")
            scheduleListenerRestart()
        }
    }

    private func listenerChanged(_ newState: NWListener.State) {
        switch newState {
        case let .failed(error):
            listener?.cancel()
            listener = nil
            if !isLinked { state = .failed("Listener stopped: \(error.localizedDescription)") }
            scheduleListenerRestart()
        default:
            break
        }
    }

    private func scheduleListenerRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.listener == nil else { return }
            self.startListener()
        }
    }

    /// A PS5 connected. Only the one the user chose is let in; a new connection from it
    /// replaces the old one.
    private func accept(_ conn: NWConnection) {
        guard case let .hostPort(host, _) = conn.endpoint, Self.hostString(host) == consoleIP else {
            conn.cancel()
            return
        }
        closeConnection()
        connection = conn
        inbound = Data()
        conn.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor in self?.connectionChanged(newState, on: conn) }
        }
        conn.start(queue: queue)
    }

    private func connectionChanged(_ newState: NWConnection.State, on conn: NWConnection) {
        guard conn === connection else { return }
        switch newState {
        case .ready:
            state = .connected
            Haptics.success()
            receive(on: conn)
            sender.attach(conn)
        case .failed, .cancelled:
            lostPS5()
        default:
            break
        }
    }

    private func lostPS5() {
        closeConnection()
        if state == .connected || state == .idle { state = .connecting }
        // The payload reconnects by itself (it re-scans the Wi-Fi) as long as we keep listening.
        if listener == nil { startListener() }
    }

    private func closeConnection() {
        sender.detach(sayGoodbye: false)
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    /// Reads what the PS5 sends back: a HelloFrame (name, firmware) and RumbleFrames.
    private func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, conn === self.connection else { return }
                if let data, !data.isEmpty { self.parseInbound(data) }
                if isComplete || error != nil {
                    self.lostPS5()
                } else {
                    self.receive(on: conn)
                }
            }
        }
    }

    private func parseInbound(_ data: Data) {
        inbound.append(data)
        while inbound.count >= 4 {
            let bytes = [UInt8](inbound.prefix(4))
            let magic = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            if magic == Ghostpad.helloMagic {
                guard inbound.count >= Ghostpad.helloSize else { return }
                let frame = [UInt8](inbound.prefix(Ghostpad.helloSize))
                let name = String(decoding: frame[28..<92].prefix { $0 != 0 }, as: UTF8.self)
                let firmware = String(decoding: frame[12..<28].prefix { $0 != 0 }, as: UTF8.self)
                consoleName = (name.isEmpty ? "PS5" : name) + (firmware.isEmpty ? "" : " (FW \(firmware))")
                inbound.removeFirst(Ghostpad.helloSize)
            } else if magic == Ghostpad.rumbleMagic {
                guard inbound.count >= Ghostpad.rumbleSize else { return }
                inbound.removeFirst(Ghostpad.rumbleSize)   // rumble isn't used by the phone
            } else {
                inbound.removeFirst()                      // resync on unknown bytes
            }
        }
    }

    // MARK: finding PS5s (only when the user asks)

    private func checkLoader() async {
        guard !isLinked else { return }
        let ip = consoleIP
        guard !ip.isEmpty else { return }
        let port = await Self.probe(ip, port: Ghostpad.loaderPort, timeout: 1.5)
        guard !isLinked, ip == consoleIP else { return }
        state = port == .open ? .loaderOnly : .connecting
    }

    /// Auto detect: asks every address on your Wi-Fi /24 whether it's a PS5, and checks
    /// each for an ELF loader (port 9021). Lists what it finds; doesn't select any.
    func scan() async {
        guard scanProgress == nil else { return }
        scanError = nil
        foundDevices = []
        guard let myIP = Self.wifiIPv4() else {
            scanError = "Not on Wi-Fi"
            return
        }
        scanProgress = 0
        defer {
            scanProgress = nil
            hasScanned = true
        }

        let prefix = myIP.split(separator: ".").prefix(3).joined(separator: ".")
        let hosts = (1...254).map { "\(prefix).\($0)" }.filter { $0 != myIP }
        let batchSize = 48

        let consoles = await PlayStationDiscovery.search(hosts, wait: 2)
        var loaders = Set<String>()
        for start in stride(from: 0, to: hosts.count, by: batchSize) {
            scanProgress = start * 100 / hosts.count
            let batch = hosts[start..<min(start + batchSize, hosts.count)]
            await withTaskGroup(of: (String, PortState).self) { group in
                for host in batch {
                    // Give known PS5s longer to answer; their Wi-Fi can be slow to wake.
                    let timeout = consoles[host] == nil ? 0.8 : 2.0
                    group.addTask { (host, await Self.probe(host, port: Ghostpad.loaderPort, timeout: timeout)) }
                }
                for await (host, port) in group where port == .open { loaders.insert(host) }
            }
        }

        foundDevices = loaders.union(consoles.keys)
            .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            .map { ip in
                DetectedDevice(ip: ip, isPS5: consoles[ip] != nil, name: consoles[ip]?.name,
                               inRestMode: consoles[ip]?.inRestMode ?? false,
                               loaderRunning: loaders.contains(ip), answered: true)
            }
    }

    /// Manual ping: checks one address. Doesn't select it.
    func ping(_ ip: String) async -> DetectedDevice {
        async let consoles = PlayStationDiscovery.search([ip], wait: 1.5)
        async let port = Self.probe(ip, port: Ghostpad.loaderPort, timeout: 2)
        let (reply, state) = (await consoles[ip], await port)
        return DetectedDevice(ip: ip, isPS5: reply != nil, name: reply?.name,
                              inRestMode: reply?.inRestMode ?? false,
                              loaderRunning: state == .open,
                              answered: reply != nil || state != .noAnswer)
    }

    enum PortState: Sendable {
        case open
        case refused        // the device is there, but nothing is listening on that port
        case noAnswer
    }

    /// TCP connect test with a timeout.
    nonisolated static func probe(_ host: String, port: UInt16, timeout: Double) async -> PortState {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .noAnswer }
        let probeQueue = DispatchQueue(label: "probe.\(host).\(port)")
        return await withCheckedContinuation { continuation in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            var finished = false
            func finish(_ result: PortState) {
                guard !finished else { return }
                finished = true
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: result)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.open)
                case let .waiting(error), let .failed(error):
                    if case .posix(.ECONNREFUSED) = error { finish(.refused) } else { finish(.noAnswer) }
                case .cancelled: finish(.noAnswer)
                default: break
                }
            }
            conn.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + timeout) { finish(.noAnswer) }
        }
    }

    /// The iPhone's own Wi-Fi IPv4 address (interface en0).
    nonisolated static func wifiIPv4() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    nonisolated private static func hostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        case let .ipv4(address): return String("\(address)".prefix { $0 != "%" })   // drop "%en0"
        case let .ipv6(address): return "\(address)".replacingOccurrences(of: "::ffff:", with: "")
        case let .name(name, _): return name
        @unknown default: return "\(host)"
        }
    }

    // MARK: ELF upload

    /// Sends raw ELF bytes to the PS5's ELF loader (port 9021). Used by the ELF Uploader
    /// screen for a file picked from Files/iCloud, and also for the bundled Remote payload.
    func uploadELF(data: Data, to address: String? = nil) async -> RunResult {
        let host = address ?? consoleIP
        guard !host.isEmpty else {
            return RunResult(ok: false, error: "No PS5 selected. Use Scan Network first.")
        }
        if listener == nil, !consoleIP.isEmpty { startListener() }
        busy = true
        defer { busy = false }
        guard await ELFSender.send(data, to: host, port: Ghostpad.loaderPort) else {
            return RunResult(ok: false, error: "Couldn't reach the ELF loader on \(host):9021. Is it running on the PS5?")
        }
        if !isLinked, host == consoleIP { state = .connecting }
        return RunResult(ok: true, error: nil)
    }

    /// Reads a file the user picked (a security-scoped URL from a file importer) and sends it.
    func uploadELF(fileURL: URL) async -> RunResult {
        let accessing = fileURL.startAccessingSecurityScopedResource()
        defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: fileURL) else {
            return RunResult(ok: false, error: "Couldn't read that file.")
        }
        return await uploadELF(data: data)
    }

    /// Sends the bundled `ps5-client.elf` Remote payload, so the console connects back
    /// to this iPhone's listener and the PS5 Remote screen can control it.
    func deployClientPayload() async -> RunResult {
        guard let url = Bundle.main.url(forResource: Ghostpad.payloadName, withExtension: "elf"),
              let data = try? Data(contentsOf: url) else {
            return RunResult(ok: false, error: "Add ps5-client.elf to the app target first")
        }
        return await uploadELF(data: data)
    }

    // MARK: buttons (PS5 Remote)

    private func bit(for name: String) -> UInt32? {
        Ghostpad.bits[Ghostpad.normalize(name)]
    }

    private func setButton(_ name: String, down: Bool) throws {
        guard let mask = bit(for: name) else { throw LinkError("Unknown button \(name)") }
        if down { sender.press(mask) } else { sender.release(mask) }
    }

    /// Holds a button down (true) or releases it (false). Used by the Remote screen,
    /// so a button stays pressed for as long as your finger is on it.
    func setHeld(_ button: String, _ down: Bool) {
        guard isLinked else { return }
        try? setButton(button, down: down)
    }

    /// Moves an analog stick: x and y from -1 to 1 (y: -1 = up). Used by the Remote screen.
    func setStick(left: Bool, x: Double, y: Double) {
        guard isLinked else { return }
        sender.setStick(left: left, x: x, y: y)
    }

    /// Releases every button and centres both sticks (e.g. when leaving the Remote screen).
    func resetInput() { sender.releaseAll() }

    /// Call after editing the button mapping so L2/R2 analog values follow the new bits.
    func mappingChanged() { sender.refreshTriggerBits() }

    /// Presses a raw bit (0-31) once. Used by the button-mapping tool.
    func pressRawBit(_ index: Int) async {
        guard isLinked, (0..<32).contains(index) else { return }
        let mask = UInt32(1) << UInt32(index)
        sender.press(mask)
        try? await Task.sleep(for: .milliseconds(80))
        sender.release(mask)
    }
}

struct LinkError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
