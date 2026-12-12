import SwiftUI

/// Sends "button down" when your finger touches it and "button up" when you let go,
/// so a button stays pressed for as long as you hold it.
struct HoldButton<Label: View>: View {
    @EnvironmentObject private var link: ConsoleLink
    let button: String
    @ViewBuilder let label: (Bool) -> Label
    @State private var pressed = false

    var body: some View {
        label(pressed)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        Haptics.tap()
                        link.setHeld(button, true)
                    }
                    .onEnded { _ in
                        pressed = false
                        link.setHeld(button, false)
                    }
            )
            .onDisappear {
                if pressed { link.setHeld(button, false); pressed = false }
            }
    }
}

/// A virtual analog stick. Drag the knob anywhere inside the ring; it springs back to the
/// centre when you let go. Sends full analog values, not just 8 directions.
struct AnalogStick: View {
    @EnvironmentObject private var link: ConsoleLink
    let left: Bool
    var size: CGFloat = 130

    @State private var offset: CGSize = .zero
    @State private var active = false

    private var radius: CGFloat { size / 2 }
    private var knob: CGFloat { size * 0.46 }
    private let deadZone: Double = 0.08

    var body: some View {
        ZStack {
            Circle()
                .fill(.black.opacity(0.35))
                .overlay(Circle().stroke(.white.opacity(active ? 0.5 : 0.22), lineWidth: 2))
            // direction ticks
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(0.25))
                    .frame(width: 3, height: size * 0.08)
                    .offset(y: -radius + size * 0.08)
                    .rotationEffect(.degrees(Double(index) * 90))
            }
            Circle()
                .fill(
                    RadialGradient(colors: [Color(white: 0.42), Color(white: 0.18)],
                                   center: .init(x: 0.4, y: 0.35), startRadius: 2, endRadius: knob)
                )
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1.5))
                .overlay(Circle().fill(.white.opacity(0.06)).padding(knob * 0.22))
                .frame(width: knob, height: knob)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
                .offset(offset)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if !active { active = true; Haptics.soft() }
                    // Measured from the ring's centre, so a touch anywhere in the ring counts.
                    var dx = value.location.x - radius
                    var dy = value.location.y - radius
                    let limit = radius - knob / 2
                    let distance = sqrt(dx * dx + dy * dy)
                    if distance > limit, distance > 0 {
                        dx *= limit / distance
                        dy *= limit / distance
                    }
                    offset = CGSize(width: dx, height: dy)
                    var x = Double(dx / limit)
                    var y = Double(dy / limit)
                    if sqrt(x * x + y * y) < deadZone { x = 0; y = 0 }
                    link.setStick(left: left, x: x, y: y)
                }
                .onEnded { _ in
                    active = false
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { offset = .zero }
                    link.setStick(left: left, x: 0, y: 0)
                }
        )
        .onDisappear { link.setStick(left: left, x: 0, y: 0) }
    }
}

/// Round face/D-pad button with an SF Symbol.
struct RoundKey: View {
    let button: String
    let symbol: String
    var size: CGFloat = 52
    var tint: Color = .white

    var body: some View {
        HoldButton(button: button) { pressed in
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(pressed ? tint.opacity(0.35) : Color.black.opacity(0.35), in: Circle())
                .overlay(Circle().stroke(.white.opacity(pressed ? 0.6 : 0.22), lineWidth: 1.5))
                .scaleEffect(pressed ? 0.92 : 1)
        }
    }
}

/// Capsule button with a text label (shoulders, triggers, Create, Options, L3/R3).
struct PillKey: View {
    let button: String
    let label: String
    var width: CGFloat = 66
    var height: CGFloat = 36

    var body: some View {
        HoldButton(button: button) { pressed in
            Text(label)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: width, height: height)
                .background(pressed ? Color.white.opacity(0.35) : Color.black.opacity(0.35), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(pressed ? 0.6 : 0.22), lineWidth: 1.5))
        }
    }
}

/// The D-pad as four keys in a cross.
struct DPad: View {
    var key: CGFloat = 50

    var body: some View {
        VStack(spacing: 4) {
            RoundKey(button: "UP", symbol: "arrowtriangle.up.fill", size: key)
            HStack(spacing: 4) {
                RoundKey(button: "LEFT", symbol: "arrowtriangle.left.fill", size: key)
                Color.clear.frame(width: key, height: key)
                RoundKey(button: "RIGHT", symbol: "arrowtriangle.right.fill", size: key)
            }
            RoundKey(button: "DOWN", symbol: "arrowtriangle.down.fill", size: key)
        }
    }
}

/// Triangle, circle, cross, square in PlayStation colours.
struct FaceButtons: View {
    var key: CGFloat = 50

    var body: some View {
        VStack(spacing: 4) {
            RoundKey(button: "TRIANGLE", symbol: "triangle", size: key, tint: Color(hex: 0x40E0B0))
            HStack(spacing: 4) {
                RoundKey(button: "SQUARE", symbol: "square", size: key, tint: Color(hex: 0xF27BD8))
                Color.clear.frame(width: key, height: key)
                RoundKey(button: "CIRCLE", symbol: "circle", size: key, tint: Color(hex: 0xFF5A5F))
            }
            RoundKey(button: "CROSS", symbol: "xmark", size: key, tint: Color(hex: 0x6FA8FF))
        }
    }
}

/// The PS button.
struct PSKey: View {
    var size: CGFloat = 58

    var body: some View {
        HoldButton(button: "PS") { pressed in
            Image(systemName: "logo.playstation")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(pressed ? Color.blue : Color.blue.opacity(0.7), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 2))
                .scaleEffect(pressed ? 0.92 : 1)
        }
    }
}
