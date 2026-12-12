import SwiftUI

enum MenuTile: Identifiable, Hashable {
    case elfUploader
    case autoloader
    case scan
    case remote
    case ftp
    case essentials
    case fan

    var id: String {
        switch self {
        case .elfUploader: return "elfUploader"
        case .autoloader: return "autoloader"
        case .scan: return "scan"
        case .remote: return "remote"
        case .ftp: return "ftp"
        case .essentials: return "essentials"
        case .fan: return "fan"
        }
    }

    var title: String {
        switch self {
        case .elfUploader: return "ELF Uploader"
        case .autoloader: return "Autoloader"
        case .scan: return "Scan Network"
        case .remote: return "PS5 Remote"
        case .ftp: return "FTP"
        case .essentials: return "Essential Packages"
        case .fan: return "Fan Control"
        }
    }

    /// The short name printed on the tile.
    var shortName: String {
        switch self {
        case .elfUploader: return "Upload"
        case .autoloader: return "Autoload"
        case .scan: return "Scan"
        case .remote: return "Remote"
        case .ftp: return "FTP"
        case .essentials: return "Packages"
        case .fan: return "Fan"
        }
    }

    /// The tile's cover colours, light then dark.
    var colors: [Color] {
        switch self {
        case .elfUploader: return [Color(hex: 0xFF5C8A), Color(hex: 0x7A1250)]
        case .autoloader: return [Color(hex: 0x9B6BFF), Color(hex: 0x32168A)]
        case .scan: return [Color(hex: 0x2FD58A), Color(hex: 0x075A55)]
        case .remote: return [Color(hex: 0x5A6384), Color(hex: 0x0D1022)]
        case .ftp: return [Color(hex: 0x3B9BFF), Color(hex: 0x0A2C94)]
        case .essentials: return [Color(hex: 0xFFAD42), Color(hex: 0x9C3310)]
        case .fan: return [Color(hex: 0x35DCE0), Color(hex: 0x0A5282)]
        }
    }

    var symbol: String {
        switch self {
        case .elfUploader: return "arrow.up.doc.fill"
        case .autoloader: return "list.number"
        case .scan: return "dot.radiowaves.left.and.right"
        case .remote: return "gamecontroller.fill"
        case .ftp: return "folder.fill"
        case .essentials: return "shippingbox.fill"
        case .fan: return "fan.fill"
        }
    }
}

/// The main tool menu. It works like a rotary phone: put your finger on a tile, drag it
/// round the ring into the "Connect here" box, and let go to open it. A plain tap does
/// nothing, and letting go anywhere else springs the dial back.
struct MainMenuScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    var onOpen: (MenuTile) -> Void

    /// Everything is drawn on a fixed canvas, then scaled to fit the screen.
    private let canvas = CGSize(width: 390, height: 844)
    private let center = CGPoint(x: 195, y: 450)
    private let radius: CGFloat = 142

    /// Where the "Connect here" box sits (0° = right, 90° = bottom).
    private let boxAngle: Double = 90
    /// How close (in degrees) a tile must be to the box to count as in it.
    private let snap: Double = 16

    /// Each tile and its resting angle on the ring.
    private let slots: [(tile: MenuTile, angle: Double)] = [
        (.autoloader, 270),
        (.essentials, 315),
        (.fan, 0),
        (.ftp, 45),
        (.scan, 135),
        (.remote, 180),
        (.elfUploader, 225),
    ]

    @State private var turn: Double = 0             // how far the dial is turned, in degrees
    @State private var dragged: MenuTile?
    @State private var fingerAngle: Double?         // nil while the finger is over the hub
    @State private var fingerTurn: Double = 0       // total finger travel, ignoring the stop
    @State private var armed = false                // the dragged tile is in the box
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / canvas.width, geo.size.height / canvas.height)

            ZStack {
                title
                    .position(x: center.x, y: 138)

                dialTrack

                core
                    .position(center)

                connectBox
                    .position(x: center.x, y: center.y + radius)
                    .zIndex(1)      // other tiles pass underneath it

                ForEach(slots, id: \.tile) { slot in
                    let angle = slot.angle + turn

                    AppTile(tile: slot.tile, lifted: dragged == slot.tile)
                        .gesture(dial(slot.tile, restingAt: slot.angle))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(slot.tile.title)
                        .accessibilityHint("Drag round to Connect Here")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier(slot.tile.id)
                        .accessibilityAction { onOpen(slot.tile) }
                        // Move out to the ring while staying upright. Done with rotations
                        // so the spring-back follows the circle.
                        .rotationEffect(.degrees(-angle))
                        .offset(x: radius)
                        .rotationEffect(.degrees(angle))
                        .position(center)
                        .zIndex(dragged == slot.tile ? 2 : 0)
                }

                statusBar
                    .position(x: center.x, y: 730)
            }
            .frame(width: canvas.width, height: canvas.height)
            .coordinateSpace(.named("dial"))
            .scaleEffect(scale)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        // If iOS cancels the touch (a call, a system swipe), don't leave the dial turned.
        .onChange(of: touching) { _, isTouching in
            if !isTouching, dragged != nil { springBack() }
        }
    }

    // MARK: dialling

    private func dial(_ tile: MenuTile, restingAt home: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("dial"))
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                if dragged == nil {
                    dragged = tile
                    fingerAngle = angle(of: value.startLocation)
                    fingerTurn = 0
                    Haptics.soft()
                }
                guard dragged == tile else { return }

                // Only circular motion counts: cutting across the middle doesn't turn the dial.
                guard let now = angle(of: value.location) else {
                    fingerAngle = nil
                    return
                }
                if let last = fingerAngle {
                    fingerTurn += (now - last).remainder(dividingBy: 360)
                }
                fingerAngle = now

                // The box is a finger stop: the tile can reach it from either side, not pass it.
                var clockwise = (boxAngle - home).truncatingRemainder(dividingBy: 360)
                if clockwise < 0 { clockwise += 360 }
                let anticlockwise = clockwise - 360
                turn = min(max(fingerTurn, anticlockwise), clockwise)

                let inBox = turn >= clockwise - snap || turn <= anticlockwise + snap
                if inBox != armed {
                    armed = inBox
                    if inBox { Haptics.tap() }
                }
            }
            .onEnded { _ in
                guard dragged == tile else { return }
                let selected = armed
                springBack()
                if selected { onOpen(tile) }
            }
    }

    /// The finger's angle around the dial, or nil if it's too close to the middle.
    private func angle(of point: CGPoint) -> Double? {
        let dx = point.x - center.x
        let dy = point.y - center.y
        guard hypot(dx, dy) > 45 else { return nil }
        return atan2(dy, dx) * 180 / .pi
    }

    private func springBack() {
        dragged = nil
        fingerAngle = nil
        armed = false
        withAnimation(.spring(response: 0.6, dampingFraction: 0.75)) { turn = 0 }
    }

    // MARK: pieces

    private var title: some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                ShapeRow(size: 13)
                Text("PS5 Controller")
                    .font(.system(size: 36, weight: .light))
                    .tracking(1)
                    .shadow(color: .hackCyan.opacity(0.7), radius: 14)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("PS5 Controller")

            // Tapping the credit opens the developer's X page.
            Link(destination: URL(string: "https://x.com/mrcreator1")!) {
                Text("Developed by @mrcreator1")
                    .font(.system(size: 14, weight: .medium))
                    .tracking(1.5)
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Developed by mrcreator1. Opens X.")
            .accessibilityIdentifier("developerLink")
        }
        .foregroundStyle(.white)
    }

    /// The ring the tiles ride on, with a notched inner dial that turns with them.
    private var dialTrack: some View {
        ZStack {
            Circle()
                .stroke(AngularGradient(colors: [.white.opacity(0.08), .hackCyan.opacity(0.9), .white.opacity(0.08),
                                                 .white.opacity(0.3), .white.opacity(0.08)],
                                        center: .center),
                        lineWidth: 1.5)
                .frame(width: radius * 2, height: radius * 2)
                .shadow(color: .hackCyan.opacity(0.8), radius: 8)
            Circle()
                .stroke(.white.opacity(armed ? 0.8 : 0.28), style: StrokeStyle(lineWidth: 6, dash: [1.5, 8]))
                .frame(width: 184, height: 184)
                .rotationEffect(.degrees(turn))
        }
        .position(center)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The glowing middle: says what's in your hand.
    private var core: some View {
        let glow = dragged?.colors[0] ?? .hackCyan

        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [glow.opacity(armed ? 0.75 : 0.35), .clear],
                                     center: .center, startRadius: 0, endRadius: 95))
                .frame(width: 190, height: 190)
            VStack(spacing: 8) {
                if let dragged {
                    Image(systemName: dragged.symbol)
                        .font(.system(size: 34, weight: .light))
                        .frame(height: 38)
                } else {
                    ShapeRow(size: 17)
                        .frame(height: 38)
                }
                Text(dragged?.title ?? "Rotate")
                    .font(.system(size: 22, weight: .regular))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(armed ? "Release to open" : dragged == nil ? "Drag a tile down" : "Keep turning")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(armed ? 1 : 0.6))
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .frame(width: 145)
        }
        .animation(.easeOut(duration: 0.2), value: armed)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drag an item to Connect Here")
    }

    /// The fixed target at the bottom of the dial.
    private var connectBox: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        return ZStack {
            shape.fill(armed ? Color.white : Color(hex: 0x0B2A6B).opacity(0.85))
            shape.strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: armed ? [] : [7, 5]))
            VStack(spacing: 5) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 22))
                Text("Connect\nHere")
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(armed ? Color(hex: 0x0B2A6B) : .white)
        }
        .frame(width: 86, height: 86)
        .scaleEffect(armed ? 1.28 : 1)
        .shadow(color: armed ? .white.opacity(0.9) : .hackCyan.opacity(0.7), radius: armed ? 22 : 10)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: armed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Connect here")
        .accessibilityIdentifier("connectBox")
    }

    /// Which PS5 is selected, if any.
    private var statusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .shadow(color: statusColor, radius: 5)
            Text(link.consoleIP.isEmpty ? "No PS5 selected" : "\(link.consoleIP)  ·  \(statusWord)")
                .font(.system(size: 15, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .frame(height: 46)
        .background(.white.opacity(0.1), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(link.consoleIP.isEmpty ? "No PS5 selected" : "PS5 \(link.consoleIP): \(link.statusText)")
        .accessibilityIdentifier("statusBar")
    }

    private var statusWord: String {
        switch link.state {
        case .connected: return "Online"
        case .loaderOnly: return "Found"
        case .connecting: return "Waiting"
        case .idle, .failed: return "Offline"
        }
    }

    private var statusColor: Color {
        guard !link.consoleIP.isEmpty else { return .gray }
        switch link.state {
        case .connected: return .green
        case .loaderOnly: return .hackCyan
        case .connecting: return .yellow
        case .idle, .failed: return .gray
        }
    }
}

// MARK: - Tiles

/// A PS5-style app tile: rounded square cover art, with a white focus ring when picked up.
private struct AppTile: View {
    let tile: MenuTile
    var lifted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)

        ZStack {
            shape.fill(LinearGradient(colors: tile.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            // A big faint copy of the symbol as cover art.
            Image(systemName: tile.symbol)
                .font(.system(size: 62, weight: .bold))
                .foregroundStyle(.white.opacity(0.13))
                .offset(x: 22, y: -16)
            LinearGradient(colors: [.white.opacity(0.25), .clear], startPoint: .top, endPoint: .center)
            VStack(spacing: 6) {
                Image(systemName: tile.symbol)
                    .font(.system(size: 28, weight: .medium))
                    .frame(height: 33)
                Text(tile.shortName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .padding(.horizontal, 5)
        }
        .frame(width: 80, height: 80)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.25), lineWidth: 1))
        .padding(5)
        .overlay {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .strokeBorder(.white, lineWidth: 2.5)
                .opacity(lifted ? 1 : 0)
        }
        .contentShape(Rectangle())
        .compositingGroup()
        .shadow(color: lifted ? tile.colors[0] : .black.opacity(0.45), radius: lifted ? 18 : 8, y: lifted ? 0 : 5)
        .scaleEffect(lifted ? 1.12 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: lifted)
    }
}

/// Triangle, circle, cross, square in their controller colours.
private struct ShapeRow: View {
    let size: CGFloat

    var body: some View {
        HStack(spacing: size) {
            Image(systemName: "triangle").foregroundStyle(Color(hex: 0x40E0B0))
            Image(systemName: "circle").foregroundStyle(Color(hex: 0xFF6A6F))
            Image(systemName: "xmark").foregroundStyle(Color(hex: 0x7FB2FF))
            Image(systemName: "square").foregroundStyle(Color(hex: 0xF58BDC))
        }
        .font(.system(size: size, weight: .semibold))
    }
}
