import SwiftUI
import UIKit

/// A full PS5 controller on the phone: both analog sticks, D-pad, face buttons, L1/L2/R1/R2,
/// L3/R3, Create, Options, touchpad and PS. Works in portrait and landscape: rotate the
/// phone, or tap the rotate button if rotation lock is on.
struct ControllerScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    var onClose: () -> Void

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                LinearGradient(colors: [Color(hex: 0x15172B), Color(hex: 0x07080F)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                if landscape {
                    LandscapePad(size: geo.size)
                } else {
                    PortraitPad(size: geo.size)
                }

                TopBar(landscape: landscape, onClose: onClose)
                    .position(x: geo.size.width / 2, y: landscape ? 26 : max(48, geo.size.height * 0.075))

                if !link.isLinked {
                    RemoteGate(onClose: onClose)     // no controls until the PS5 is connected
                }
            }
        }
        .ignoresSafeArea()
        .onAppear { RotationLock.allow(.allButUpsideDown) }
        .onDisappear {
            link.resetInput()
            RotationLock.allow(.portrait, rotateTo: .portrait)
        }
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @EnvironmentObject private var link: ConsoleLink
    let landscape: Bool
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            circleButton("xmark") { onClose() }

            HStack(spacing: 6) {
                Circle()
                    .fill(link.isLinked ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(link.isLinked ? (link.consoleName ?? "PS5 connected") : "Not connected")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(.white.opacity(0.08), in: Capsule())

            circleButton(landscape ? "iphone" : "iphone.landscape") {
                Haptics.tap()
                RotationLock.allow(.allButUpsideDown, rotateTo: landscape ? .portrait : .landscapeRight)
            }
        }
    }

    private func circleButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.12), in: Circle())
        }
    }
}

// MARK: - Layouts

/// Places a control at a fraction of the screen (0...1 across, 0...1 down).
private struct Place<Content: View>: View {
    let size: CGSize
    let x: CGFloat
    let y: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content.position(x: size.width * x, y: size.height * y)
    }
}

/// Held sideways like a real controller: sticks at the bottom, D-pad and face buttons
/// above them, shoulders along the top.
private struct LandscapePad: View {
    let size: CGSize

    var body: some View {
        let key = min(48, size.height * 0.115)
        let stick = min(150, size.height * 0.34)
        let pill = min(66, size.width * 0.08)

        ZStack {
            Place(size: size, x: 0.12, y: 0.13) { PillKey(button: "L2", label: "L2", width: pill) }
            Place(size: size, x: 0.24, y: 0.13) { PillKey(button: "L1", label: "L1", width: pill) }
            Place(size: size, x: 0.76, y: 0.13) { PillKey(button: "R1", label: "R1", width: pill) }
            Place(size: size, x: 0.88, y: 0.13) { PillKey(button: "R2", label: "R2", width: pill) }

            Place(size: size, x: 0.16, y: 0.45) { DPad(key: key) }
            Place(size: size, x: 0.84, y: 0.45) { FaceButtons(key: key) }

            Place(size: size, x: 0.36, y: 0.33) { PillKey(button: "CREATE", label: "Create", width: pill, height: 30) }
            Place(size: size, x: 0.50, y: 0.33) { PillKey(button: "TOUCHPAD", label: "Touchpad", width: size.width * 0.14, height: 30) }
            Place(size: size, x: 0.64, y: 0.33) { PillKey(button: "OPTIONS", label: "Options", width: pill, height: 30) }
            Place(size: size, x: 0.50, y: 0.53) { PSKey(size: min(56, size.height * 0.14)) }
            Place(size: size, x: 0.50, y: 0.72) { PillKey(button: "L3", label: "L3", width: 44, height: 30) }
            Place(size: size, x: 0.50, y: 0.87) { PillKey(button: "R3", label: "R3", width: 44, height: 30) }

            Place(size: size, x: 0.35, y: 0.78) { AnalogStick(left: true, size: stick) }
            Place(size: size, x: 0.65, y: 0.78) { AnalogStick(left: false, size: stick) }
        }
    }
}

/// Held upright: shoulders and system buttons on top, D-pad and face buttons in the
/// middle, both sticks at the bottom under your thumbs.
private struct PortraitPad: View {
    let size: CGSize

    var body: some View {
        let key = min(50, size.width * 0.12)
        let stick = min(150, size.width * 0.38)
        let pill = min(64, size.width * 0.16)

        ZStack {
            Place(size: size, x: 0.13, y: 0.155) { PillKey(button: "L2", label: "L2", width: pill) }
            Place(size: size, x: 0.32, y: 0.155) { PillKey(button: "L1", label: "L1", width: pill) }
            Place(size: size, x: 0.68, y: 0.155) { PillKey(button: "R1", label: "R1", width: pill) }
            Place(size: size, x: 0.87, y: 0.155) { PillKey(button: "R2", label: "R2", width: pill) }

            Place(size: size, x: 0.15, y: 0.24) { PillKey(button: "CREATE", label: "Create", width: pill, height: 32) }
            Place(size: size, x: 0.50, y: 0.24) { PillKey(button: "TOUCHPAD", label: "Touchpad", width: size.width * 0.36, height: 40) }
            Place(size: size, x: 0.85, y: 0.24) { PillKey(button: "OPTIONS", label: "Options", width: pill, height: 32) }
            Place(size: size, x: 0.50, y: 0.34) { PSKey(size: 60) }

            Place(size: size, x: 0.25, y: 0.50) { DPad(key: key) }
            Place(size: size, x: 0.75, y: 0.50) { FaceButtons(key: key) }

            Place(size: size, x: 0.27, y: 0.75) { AnalogStick(left: true, size: stick) }
            Place(size: size, x: 0.73, y: 0.75) { AnalogStick(left: false, size: stick) }
            Place(size: size, x: 0.27, y: 0.89) { PillKey(button: "L3", label: "L3", width: 56, height: 32) }
            Place(size: size, x: 0.73, y: 0.89) { PillKey(button: "R3", label: "R3", width: 56, height: 32) }
        }
    }
}

// MARK: - Rotation (the phone UI stays portrait; this screen can rotate)

/// The phone UI stays portrait. Only the Controller app unlocks landscape.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }
}

enum RotationLock {
    /// Sets which orientations are allowed and, optionally, rotates to one right away.
    @MainActor
    static func allow(_ mask: UIInterfaceOrientationMask, rotateTo preferred: UIInterfaceOrientationMask? = nil) {
        AppDelegate.orientationLock = mask
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        if let preferred {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: preferred)) { _ in }
        }
    }

    @MainActor
    static var isLandscape: Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.interfaceOrientation.isLandscape ?? false
    }
}
