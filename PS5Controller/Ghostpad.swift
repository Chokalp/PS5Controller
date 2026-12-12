import Foundation

/// Wire format of the ps5-client.elf payload (ps5-gamepad-bridge, "Ghostpad VDI path").
///
/// The PS5 is the TCP *client*: it scans your Wi-Fi for a device listening on port 8471
/// and connects to it. This app is that device. Over the connection we stream one
/// 32-byte little-endian PadFrame per tick:
///
///   off sz  field
///   0   4   magic   "PADC" (0x43444150)
///   4   4   seq     frame counter
///   8   4   buttons PS5 button bits (below)
///   12  4   lx, ly, rx, ry  sticks, 128 = centred
///   16  2   l2, r2  triggers 0-255
///   18  4   rsvd    byte 0 = pad connected (1) / gone (0)
///   22  8   ts      milliseconds
///   30  2   pad     0
///
/// The PS5 sends back a 92-byte HelloFrame ("GPHI") with its name and firmware, and
/// 8-byte RumbleFrames ("RMBL"), which we ignore.
enum Ghostpad {
    static let listenPort: UInt16 = 8471   // the PS5 Remote payload connects to the iPhone here
    static let loaderPort: UInt16 = 9021   // PS5 ELF loader, used to send any ELF (ELF Uploader)
    static let payloadName = "ps5-client"  // ps5-client.elf bundled in the app (Remote feature, optional)

    static let frameMagic: UInt32 = 0x4344_4150   // "PADC"
    static let helloMagic: UInt32 = 0x4948_5047   // "GPHI"
    static let rumbleMagic: UInt32 = 0x4C42_4D52  // "RMBL"
    static let helloSize = 92
    static let rumbleSize = 8

    static let allButtons = [
        "UP", "DOWN", "LEFT", "RIGHT", "CROSS", "CIRCLE", "SQUARE", "TRIANGLE",
        "L1", "R1", "L2", "R2", "L3", "R3", "OPTIONS", "CREATE", "PS", "TOUCHPAD",
    ]

    /// Friendly names usable in macros.
    static let aliases = ["SELECT": "CROSS", "X": "CROSS", "BACK": "CIRCLE", "O": "CIRCLE", "SHARE": "CREATE"]

    /// Button bits, taken from the payload's padframe.h (confirmed working from a Mac).
    static let defaultBits: [String: UInt32] = [
        "CREATE": 0x0000_0001, "L3": 0x0000_0002, "R3": 0x0000_0004, "OPTIONS": 0x0000_0008,
        "UP": 0x0000_0010, "RIGHT": 0x0000_0020, "DOWN": 0x0000_0040, "LEFT": 0x0000_0080,
        "L2": 0x0000_0100, "R2": 0x0000_0200, "L1": 0x0000_0400, "R1": 0x0000_0800,
        "TRIANGLE": 0x0000_1000, "CIRCLE": 0x0000_2000, "CROSS": 0x0000_4000, "SQUARE": 0x0000_8000,
        "PS": 0x0001_0000, "TOUCHPAD": 0x0010_0000,
    ]

    private static let storeKey = "ghostpadBits"

    static var bits: [String: UInt32] {
        get {
            guard let saved = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: Int] else { return defaultBits }
            var merged = defaultBits
            for (name, value) in saved { merged[name] = UInt32(truncatingIfNeeded: value) }
            return merged
        }
        set {
            UserDefaults.standard.set(newValue.mapValues { Int($0) }, forKey: storeKey)
        }
    }

    static func resetBits() { UserDefaults.standard.removeObject(forKey: storeKey) }

    static func normalize(_ name: String) -> String {
        let upper = name.uppercased()
        return aliases[upper] ?? upper
    }

    /// One 32-byte PadFrame. `connected: false` tells the payload to remove the controller.
    /// `l2`/`r2` are the analog trigger values (PadSender fills them in from the L2/R2 bits).
    static func frame(buttons: UInt32, seq: UInt32, connected: Bool = true, l2: UInt8 = 0, r2: UInt8 = 0,
                      lx: UInt8 = 128, ly: UInt8 = 128, rx: UInt8 = 128, ry: UInt8 = 128) -> Data {
        var data = Data(capacity: 32)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(frameMagic)
        append(seq)
        append(buttons)
        data.append(contentsOf: [lx, ly, rx, ry, l2, r2])              // sticks (128 = centre), triggers
        append(UInt32(connected ? 1 : 0))                              // rsvd: connected flag
        append(UInt64(Date().timeIntervalSince1970 * 1000))            // ts
        append(UInt16(0))                                              // pad
        return data
    }
}
