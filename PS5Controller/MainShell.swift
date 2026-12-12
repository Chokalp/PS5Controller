import SwiftUI
import UIKit

enum MainScreen: Equatable {
    case menu
    case elfUploader
    case autoloader
    case scan
    case remote
    case ftp
    case essentials
    case fan
}

/// The app's root: background plus whichever screen is showing.
struct MainShell: View {
    @EnvironmentObject private var link: ConsoleLink
    @StateObject private var autoloader = Autoloader()   // lives here so a run survives leaving the screen
    @StateObject private var ftp = FTPBrowser()          // lives here so settings and the open folder are kept
    @StateObject private var fan = FanController()       // lives here so a change finishes if you leave
    @State private var screen: MainScreen = .menu

    var body: some View {
        ZStack {
            Background(dimmed: screen == .remote)

            switch screen {
            case .menu:
                MainMenuScreen(onOpen: open)
                    .transition(.opacity)
            case .elfUploader:
                ELFUploaderScreen(onClose: { go(.menu) })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .autoloader:
                AutoloaderScreen(onClose: { go(.menu) })
                    .environmentObject(autoloader)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .scan:
                ScanScreen(onClose: { go(.menu) })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .essentials:
                EssentialsScreen(onClose: { go(.menu) })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .ftp:
                FTPScreen(onClose: { go(.menu) })
                    .environmentObject(ftp)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .fan:
                FanScreen(onClose: { go(.menu) }, onScan: { go(.scan) })
                    .environmentObject(fan)
                    .environmentObject(ftp)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .remote:
                ControllerScreen(onClose: { go(.menu) })
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
    }

    private func go(_ next: MainScreen) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { screen = next }
    }

    private func open(_ tile: MenuTile) {
        Haptics.tap()
        switch tile {
        case .elfUploader: go(.elfUploader)
        case .autoloader: go(.autoloader)
        case .scan: go(.scan)
        case .remote: go(.remote)
        case .ftp: go(.ftp)
        case .essentials: go(.essentials)
        case .fan: go(.fan)
        }
    }
}

// MARK: - Background

/// A PS5-style backdrop: deep blue, slow ribbons of light and drifting sparks.
struct Background: View {
    var dimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(stops: [.init(color: Color(hex: 0x01030C), location: 0),
                                   .init(color: Color(hex: 0x05143F), location: 0.45),
                                   .init(color: Color(hex: 0x0B327F), location: 0.8),
                                   .init(color: Color(hex: 0x020A20), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(hex: 0x2F7BFF).opacity(0.4), .clear],
                           center: UnitPoint(x: 0.9, y: 0.7), startRadius: 0, endRadius: 340)

            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || dimmed)) { timeline in
                LightWaves(time: timeline.date.timeIntervalSinceReferenceDate)
            }

            if dimmed {
                Color.black.opacity(0.35)
            }
        }
        .ignoresSafeArea()
    }
}

private struct LightWaves: View {
    let time: Double

    var body: some View {
        Canvas { context, size in
            context.blendMode = .plusLighter

            // Ribbons: bundles of fine lines that drift past each other.
            let ribbons: [(y: Double, height: Double, speed: Double, phase: Double, color: Color)] = [
                (0.70, 0.070, 0.32, 0.0, Color(hex: 0x3D8BFF)),
                (0.77, 0.055, -0.22, 2.1, Color(hex: 0x7FD4FF)),
                (0.85, 0.045, 0.16, 4.0, Color(hex: 0xFFC46B)),
            ]
            for ribbon in ribbons {
                for line in 0..<16 {
                    let k = Double(line) / 15
                    var path = Path()
                    for step in 0...40 {
                        let x = Double(step) / 40
                        let swell = sin(x * 4.2 + time * ribbon.speed + ribbon.phase + k * 1.3)
                        let ripple = sin(x * 7.5 - time * ribbon.speed * 0.7 + k * 2.4)
                        let spread = (k - 0.5) * 0.07 * sin(x * 3 + time * 0.2 + ribbon.phase)
                        let y = ribbon.y + ribbon.height * (swell * 0.8 + ripple * 0.35) + spread
                        let point = CGPoint(x: x * size.width, y: y * size.height)
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    let strength = 0.07 + 0.2 * (1 - abs(k - 0.5) * 2)
                    context.stroke(path, with: .color(ribbon.color.opacity(strength)), lineWidth: 1)
                }
            }

            // Sparks drifting upwards.
            for index in 0..<80 {
                let seed = Double(index + 1)
                func random(_ n: Double) -> Double {
                    let v = sin(seed * n) * 43758.5453
                    return v - v.rounded(.down)
                }
                var y = random(78.233) - time * (0.006 + random(12.9898) * 0.018)
                y -= y.rounded(.down)
                let x = random(39.425) + 0.02 * sin(time * 0.4 + seed)
                let r = 0.5 + random(93.17) * 1.5
                let twinkle = 0.35 + 0.3 * sin(time * (0.6 + random(5.3)) + seed)
                let color = index % 4 == 0 ? Color(hex: 0xFFD296) : .white
                let dot = CGRect(x: x * size.width, y: y * size.height, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: dot), with: .color(color.opacity(twinkle)))
                if r > 1.5 {
                    context.fill(Path(ellipseIn: dot.insetBy(dx: -r * 2, dy: -r * 2)),
                                 with: .color(color.opacity(twinkle * 0.14)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Haptics

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func soft() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
