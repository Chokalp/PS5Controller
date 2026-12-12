import Foundation
import Network

/// Streams controller frames to the PS5 on its own background timer.
///
/// Sending lives here, not on the main thread, because iOS pauses main-thread timers
/// while a finger is on the screen or a list scrolls. Every press is also held for at
/// least `minHold`, so a quick tap is never shorter than the PS5's own sampling and
/// always registers.
final class PadSender: @unchecked Sendable {
    static let rate: Double = 120          // frames per second
    static let minHold: Double = 0.08      // seconds; shortest press the PS5 will see

    private let queue = DispatchQueue(label: "ghostpad.sender", qos: .userInteractive)
    private let lock = NSLock()

    private var connection: NWConnection?
    private var timer: DispatchSourceTimer?
    private var buttons: UInt32 = 0
    private var seq: UInt32 = 0
    private var pressedAt: [UInt32: Double] = [:]   // mask -> time it went down
    private var generation: [UInt32: Int] = [:]     // stops an old delayed release from cancelling a new press
    private var l2Mask: UInt32 = 0
    private var r2Mask: UInt32 = 0
    private var sticks: [UInt8] = [128, 128, 128, 128]   // lx, ly, rx, ry

    /// Called (on a background queue) when a send fails.
    var onError: (@Sendable () -> Void)?

    // MARK: connection

    func attach(_ conn: NWConnection) {
        refreshTriggerBits()
        lock.lock()
        connection = conn
        buttons = 0
        pressedAt = [:]
        sticks = [128, 128, 128, 128]
        lock.unlock()

        let newTimer = DispatchSource.makeTimerSource(queue: queue)
        newTimer.schedule(deadline: .now(), repeating: 1.0 / Self.rate, leeway: .milliseconds(1))
        newTimer.setEventHandler { [weak self] in self?.sendFrame() }
        timer?.cancel()
        timer = newTimer
        newTimer.resume()
    }

    /// Stops sending. With `sayGoodbye`, tells the payload to remove the controller first.
    func detach(sayGoodbye: Bool) {
        timer?.cancel()
        timer = nil
        lock.lock()
        let conn = connection
        connection = nil
        buttons = 0
        pressedAt = [:]
        sticks = [128, 128, 128, 128]
        seq &+= 1
        let goodbye = Ghostpad.frame(buttons: 0, seq: seq, connected: false)
        lock.unlock()
        guard let conn else { return }
        if sayGoodbye {
            conn.send(content: goodbye, completion: .contentProcessed { _ in conn.cancel() })
        } else {
            conn.cancel()
        }
    }

    /// Re-reads which bits are L2/R2 (call after changing the button mapping).
    func refreshTriggerBits() {
        let bits = Ghostpad.bits
        lock.lock()
        l2Mask = bits["L2"] ?? 0
        r2Mask = bits["R2"] ?? 0
        lock.unlock()
    }

    // MARK: buttons

    func press(_ mask: UInt32) {
        lock.lock()
        buttons |= mask
        pressedAt[mask] = Self.now()
        generation[mask, default: 0] += 1
        lock.unlock()
        queue.async { [weak self] in self?.sendFrame() }   // send immediately, don't wait for the tick
    }

    func release(_ mask: UInt32) {
        lock.lock()
        let held = Self.now() - (pressedAt[mask] ?? 0)
        let token = generation[mask, default: 0]
        lock.unlock()

        let remaining = Self.minHold - held
        if remaining <= 0 {
            finishRelease(mask, token: token)
        } else {
            queue.asyncAfter(deadline: .now() + remaining) { [weak self] in
                self?.finishRelease(mask, token: token)
            }
        }
    }

    /// Moves a stick. x and y go from -1 to 1 (y: -1 = up), 0 = centred.
    /// The background timer picks the new position up on its next frame.
    func setStick(left: Bool, x: Double, y: Double) {
        func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, ((max(-1, min(1, v)) + 1) * 127.5).rounded()))) }
        lock.lock()
        if left { sticks[0] = byte(x); sticks[1] = byte(y) } else { sticks[2] = byte(x); sticks[3] = byte(y) }
        lock.unlock()
    }

    func releaseAll() {
        lock.lock()
        buttons = 0
        pressedAt = [:]
        sticks = [128, 128, 128, 128]
        for key in generation.keys { generation[key, default: 0] += 1 }
        lock.unlock()
        queue.async { [weak self] in self?.sendFrame() }
    }

    private func finishRelease(_ mask: UInt32, token: Int) {
        lock.lock()
        guard generation[mask, default: 0] == token else { lock.unlock(); return }   // pressed again since
        buttons &= ~mask
        pressedAt[mask] = nil
        lock.unlock()
        queue.async { [weak self] in self?.sendFrame() }
    }

    // MARK: sending

    private func sendFrame() {
        lock.lock()
        guard let conn = connection else { lock.unlock(); return }
        seq &+= 1
        let current = buttons
        let l2: UInt8 = current & l2Mask != 0 ? 255 : 0
        let r2: UInt8 = current & r2Mask != 0 ? 255 : 0
        let data = Ghostpad.frame(buttons: current, seq: seq, l2: l2, r2: r2,
                                  lx: sticks[0], ly: sticks[1], rx: sticks[2], ry: sticks[3])
        lock.unlock()
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil, let self else { return }
            self.lock.lock()
            let stillCurrent = self.connection === conn   // ignore errors from an old connection
            self.lock.unlock()
            if stillCurrent { self.onError?() }
        })
    }

    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }
}
