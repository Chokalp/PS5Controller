import SwiftUI
import Charts

/// Live console temperature, and how hard the fan should work to hold it down.
struct FanScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    @EnvironmentObject private var fan: FanController
    @EnvironmentObject private var ftp: FTPBrowser          // for the FTP port and login
    @Environment(\.scenePhase) private var scenePhase
    var onClose: () -> Void
    var onScan: () -> Void

    private enum Change: Equatable {
        case target(Int, name: String)
        case original, undo
    }

    @State private var pending: Change?
    @State private var custom = 70.0
    @State private var customTouched = false

    private var settings: FTPSettings {
        FTPSettings(host: link.consoleIP, port: UInt16(exactly: ftp.port) ?? 2121,
                    username: ftp.username, password: ftp.password)
    }

    private var connected: Bool { !link.consoleIP.isEmpty && fan.phase == .ready }
    private var live: FanReading? { connected ? fan.reading : nil }
    private var temperature: Int? { live?.temperature }
    private var target: Int? { live?.target }
    private var heat: Heat { Heat(temperature) }
    private var highest: Int { min(FanSetting.range.upperBound, live?.stock ?? FanSetting.range.upperBound) }

    /// The on-screen fan turns as hard as the real one.
    private var spin: Double {
        guard let live else { return 0 }
        return 0.25 + Double(live.fanPercent ?? 30) / 100 * 2.4
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    connectionPill
                    hero
                    if !connected { problemCard }
                    if connected {
                        tiles
                        scale
                        if fan.history.count > 2 { graph }
                    }
                    status
                    modeCards
                    if connected {
                        customCard
                        backupCard
                    }
                    Text("The target is the temperature the fan tries to hold. Lower means a harder-working, louder fan.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
            .background(
                RadialGradient(colors: [heat.color.opacity(connected ? 0.28 : 0), .clear],
                               center: .top, startRadius: 20, endRadius: 520)
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 1), value: heat)
            )
            // In its own task, so SwiftUI can't cancel a read halfway through.
            .refreshable { await Task { await fan.connect(settings) }.value }
            .navigationTitle("Fan Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await fan.connect(settings) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh")
                    .disabled(fan.busy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onClose).bold()
                }
            }
        }
        .tint(.hackCyan)
        .padding(.top, 44)
        // Reads every 5 seconds, only while this screen is up and the app is in front.
        .task(id: "\(link.consoleIP) \(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await fan.connect(settings)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { await fan.poll(settings) }
            }
        }
        .onChange(of: target, initial: true) { _, new in
            if let new, !customTouched { custom = Double(min(max(new, FanSetting.range.lowerBound), highest)) }
        }
        .alert(alertTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { change in
            Button("Apply") { apply(change) }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            Text(alertMessage(change))
        }
    }

    private var alertTitle: String {
        switch pending {
        case let .target(_, name): "Switch to \(name)?"
        case .original: "Restore the original?"
        case .undo: "Undo the last change?"
        case nil: ""
        }
    }

    private func alertMessage(_ change: Change) -> String {
        let after = "A backup is saved on your PS5 first."
        return switch change {
        case let .target(celsius, _): "The fan will aim to keep your PS5 at \(celsius) °C. \(after)"
        case .original: "Goes back to how it was before this app: \(describe(fan.original)). \(after)"
        case .undo: "Goes back to \(describe(fan.previous)). \(after)"
        }
    }

    private func apply(_ change: Change) {
        customTouched = false
        switch change {
        case let .target(celsius, _): fan.setTarget(celsius)
        case .original: fan.restoreOriginal()
        case .undo: fan.undo()
        }
    }

    // MARK: readings

    private var connectionPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(connected ? (fan.stale ? .yellow : .green) : .gray)
                .frame(width: 9, height: 9)
            Text(connected ? (fan.stale ? "Reconnecting…" : "Live from \(link.consoleIP)")
                           : link.consoleIP.isEmpty ? "No PS5 connected" : "No live readings")
                .font(.system(.footnote, design: .monospaced).bold())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.white.opacity(0.08), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("fanConnection")
    }

    /// The fan with the temperature beside it, coloured by how hot it is.
    private var hero: some View {
        HStack(spacing: 16) {
            FanGraphic(speed: spin, tint: heat.color)
                .frame(width: 150, height: 150)
                .accessibilityElement()
                .accessibilityLabel(spin > 0 ? "Fan spinning" : "Fan stopped")
                .accessibilityIdentifier("fanGraphic")
            VStack(alignment: .leading, spacing: 2) {
                Text(temperature.map { "\($0)°C" } ?? "--°C")
                    .font(.system(size: 46, weight: .black, design: .monospaced))
                    .foregroundStyle(heat.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("fanTemperature")
                Text(heat.word)
                    .font(.system(.subheadline, design: .monospaced).bold())
                    .tracking(2)
                    .foregroundStyle(heat.color)
                Text(readAt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("readAt")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(fan.stale ? 0.55 : 1)
        }
        .animation(.easeInOut, value: temperature)
    }

    private var readAt: String {
        guard let time = fan.reading?.time else { return "No reading yet" }
        let clock = time.formatted(date: .omitted, time: .standard)
        return connected && !fan.stale ? "Console temp, read at \(clock)" : "Last read at \(clock)"
    }

    private var tiles: some View {
        HStack(spacing: 8) {
            tile("CPU", live?.cpu.map { "\($0)°" }, color: Heat(live?.cpu).color)
            tile("SoC", live?.soc.map { "\($0)°" }, color: Heat(live?.soc).color)
            tile("FAN", live?.fanPercent.map { "\($0)%" }, color: .white)
            tile("TARGET", target.map { "\($0)°" }, color: .hackCyan)
        }
    }

    private func tile(_ name: String, _ value: String?, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value ?? "--")
                .font(.system(.title3, design: .monospaced).weight(.heavy))
                .foregroundStyle(color)
                .contentTransition(.numericText())
            Text(name).font(.caption2.bold()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tile-\(name)")
    }

    /// A colour bar with where the temperature is now and where the target sits.
    private var scale: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                func x(_ celsius: Int) -> CGFloat {
                    geo.size.width * CGFloat(min(max(celsius, 35), 95) - 35) / 60
                }
                return ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(stops: Heat.stops, startPoint: .leading, endPoint: .trailing))
                        .frame(height: 10)
                    if let target {
                        Rectangle().fill(.white).frame(width: 3, height: 22).offset(x: x(target) - 1.5)
                    }
                    if let temperature {
                        Circle().fill(heat.color)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                            .frame(width: 20, height: 20)
                            .shadow(color: heat.color, radius: 8)
                            .offset(x: x(temperature) - 10)
                    }
                }
                .frame(height: 22)
                .animation(.spring(response: 0.6, dampingFraction: 0.8), value: temperature)
                .animation(.spring(response: 0.6, dampingFraction: 0.8), value: target)
            }
            .frame(height: 22)
            Text(comparison)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var comparison: String {
        guard let temperature, let target else { return "Waiting for a reading…" }
        let gap = temperature - target
        if gap > 0 { return "\(gap)° above target, so the fan is pushing harder." }
        if gap == 0 { return "Right on target." }
        return "\(-gap)° under target, so the fan can relax."
    }

    private var graph: some View {
        let points = fan.history.compactMap { reading in reading.temperature.map { (reading.time, $0) } }
        let values = points.map(\.1) + [target].compactMap { $0 }
        let low = (values.min() ?? 40) - 5
        let high = (values.max() ?? 80) + 5

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Temperature").font(.subheadline.bold())
                Spacer()
                if let min = points.map(\.1).min(), let max = points.map(\.1).max() {
                    Text("low \(min)° · high \(max)°").font(.caption).foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(points, id: \.0) { time, celsius in
                    LineMark(x: .value("Time", time), y: .value("°C", celsius))
                        .foregroundStyle(heat.color)
                        .interpolationMethod(.monotone)
                }
                if let target {
                    RuleMark(y: .value("Target", target))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("target").font(.caption2).foregroundStyle(.secondary)
                        }
                }
            }
            .chartYScale(domain: low...high)
            .frame(height: 110)
        }
        .padding(12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: problems and progress

    /// Why there are no readings, and what to do about it.
    @ViewBuilder
    private var problemCard: some View {
        switch fan.phase {
        case .noConsole:
            card("No PS5 connected", "Scan your network and pick your PS5 first.") {
                Button("Scan Network", action: onScan)
            }
        case .offline:
            card("PS5 not responding", "Check that \(link.consoleIP) is on and not in rest mode.") { retry }
        case .helperOff:
            card("PS5 Upload isn't running",
                 "Fan Control talks to PS5 Upload. Start it from your payload manager or Essential Packages.") { retry }
        case .accessOff:
            card("One setting to switch on",
                 "On your PS5, open PS5 Upload → Settings → turn on “Allow other devices on the network”.\n\nThat lets devices on your Wi-Fi use PS5 Upload, so only do it on a network you trust.") { retry }
        case let .failed(reason):
            card("Couldn't read the fan", reason) { retry }
        case .checking, .ready:
            ProgressView("Looking for your PS5…")
        }
    }

    private var retry: some View {
        Button("Try Again") { Task { await fan.connect(settings) } }
    }

    private func card(_ title: String, _ detail: String, @ViewBuilder button: () -> some View) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            button()
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fanProblem")
    }

    @ViewBuilder
    private var status: some View {
        if let step = fan.step {
            HStack(spacing: 10) {
                ProgressView()
                Text(step).font(.footnote)
            }
        } else if let notice = fan.notice {
            Label(notice.text, systemImage: notice.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(notice.isProblem ? .orange : .green)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("fanNotice")
        }
    }

    // MARK: choosing

    private var modeCards: some View {
        HStack(spacing: 10) {
            ForEach(FanMode.allCases) { mode in
                modeCard(mode)
            }
        }
    }

    private func modeCard(_ mode: FanMode) -> some View {
        let selected = target == mode.temperature
        let tooHot = mode.temperature > highest
        let enabled = connected && fan.canChange && !tooHot

        return Button {
            Haptics.tap()
            if !selected { pending = .target(mode.temperature, name: mode.title) }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: mode.symbol)
                    .font(.title2)
                    .foregroundStyle(selected ? .black : mode.color)
                    .frame(height: 28)
                Text(mode.title)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("\(mode.temperature)°C")
                    .font(.system(.title3, design: .monospaced).weight(.heavy))
                Text(tooHot ? "Over PS5 limit" : mode.detail)
                    .font(.caption2)
                    .opacity(0.7)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? .black : .white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(selected ? mode.color : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(mode.color.opacity(selected ? 1 : 0.5)))
            .shadow(color: selected ? mode.color.opacity(0.7) : .clear, radius: 10)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || selected ? 1 : 0.4)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("mode-\(mode.rawValue)")
    }

    private var customCard: some View {
        let value = Int(custom.rounded())
        let range = Double(FanSetting.range.lowerBound)...Double(max(highest, FanSetting.range.lowerBound + 1))

        return VStack(spacing: 8) {
            HStack {
                Label("Custom target", systemImage: "slider.horizontal.3").font(.subheadline.bold())
                Spacer()
                Text("\(value)°C")
                    .font(.system(.title2, design: .monospaced).weight(.heavy))
                    .foregroundStyle(Heat(value).color)
                    .accessibilityIdentifier("customValue")
            }
            HStack(spacing: 12) {
                nudge("minus", -1, range)
                Slider(value: Binding(get: { custom }, set: { custom = $0.rounded(); customTouched = true }),
                       in: range, step: 1)
                    .tint(Heat(value).color)
                    .accessibilityIdentifier("customSlider")
                nudge("plus", 1, range)
            }
            HStack {
                Text("Cooler, louder")
                Spacer()
                Text("Warmer, quieter")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Button {
                pending = .target(value, name: "\(value) °C")
            } label: {
                Text("Apply \(value) °C").bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .disabled(!fan.canChange || value == target)
            .accessibilityIdentifier("applyCustom")
        }
        .padding(12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private func nudge(_ symbol: String, _ amount: Double, _ range: ClosedRange<Double>) -> some View {
        Button {
            Haptics.soft()
            custom = min(max(custom + amount, range.lowerBound), range.upperBound)
            customTouched = true
        } label: {
            Image(systemName: "\(symbol).circle.fill").font(.title2)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("custom-\(symbol)")
    }

    private var backupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Backups", systemImage: "lifepreserver")
                .font(.subheadline.bold())
            if fan.ftpOff {
                Text("Changes are locked: FTP isn't running, so the app can't make a backup first.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Button("Start FTP") { fan.startFTP() }
                    .buttonStyle(.bordered)
                    .disabled(fan.busy)
            } else if let problem = fan.backupError {
                Text("Changes are locked until a backup works. \(problem)")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else {
                Text("Original: \(describe(fan.original)). A new copy is saved before every change (\(fan.backupCount) so far).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("backupText")
                HStack {
                    Button {
                        pending = .undo
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
                    }
                    .disabled(!fan.canChange || fan.previous == nil)
                    .accessibilityIdentifier("undoChange")
                    Button {
                        pending = .original
                    } label: {
                        Label("Original", systemImage: "lifepreserver").frame(maxWidth: .infinity)
                    }
                    .disabled(!fan.canChange)
                    .accessibilityLabel("Restore Original")
                    .accessibilityIdentifier("restoreBackup")
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private func describe(_ setting: FanSetting?) -> String {
        switch setting {
        case let .temperature(celsius): "\(celsius) °C"
        case .consoleDefault: "PS5 default"
        case nil: "reading…"
        }
    }
}

// MARK: - Heat

/// The colour and word for a temperature.
private enum Heat: Equatable {
    case unknown, cool, good, warm, hot, veryHot

    init(_ celsius: Int?) {
        guard let celsius else { self = .unknown; return }
        self = switch celsius {
        case ..<50: .cool
        case ..<65: .good
        case ..<75: .warm
        case ..<85: .hot
        default: .veryHot
        }
    }

    var color: Color {
        switch self {
        case .unknown: .gray
        case .cool: Color(hex: 0x4DB8FF)
        case .good: Color(hex: 0x4CE07A)
        case .warm: Color(hex: 0xFFD84D)
        case .hot: Color(hex: 0xFF9A3C)
        case .veryHot: Color(hex: 0xFF4D4D)
        }
    }

    var word: String {
        switch self {
        case .unknown: "OFFLINE"
        case .cool: "COOL"
        case .good: "COMFY"
        case .warm: "WARM"
        case .hot: "HOT"
        case .veryHot: "VERY HOT"
        }
    }

    /// The bar runs from 35 to 95 °C.
    static let stops: [Gradient.Stop] = [
        .init(color: Heat.cool.color, location: 0.1),
        .init(color: Heat.good.color, location: 0.37),
        .init(color: Heat.warm.color, location: 0.58),
        .init(color: Heat.hot.color, location: 0.75),
        .init(color: Heat.veryHot.color, location: 0.92),
    ]
}

// MARK: - The fan

/// A seven-blade fan that spins up and down smoothly, with air rippling off it.
private struct FanGraphic: View {
    let speed: Double       // turns per second; 0 = stopped
    let tint: Color

    @State private var motor = Motor()

    var body: some View {
        TimelineView(.animation) { timeline in
            let frame = motor.advance(to: timeline.date, target: speed)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 * 0.82

                func circle(_ r: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                }

                // Air: rings drifting outwards, brighter the faster it spins.
                let strength = min(frame.speed / 2, 1)
                if strength > 0.02 {
                    for ring in 0..<3 {
                        let t = (frame.air + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
                        context.stroke(circle(radius * (1.06 + 0.18 * t)),
                                       with: .color(tint.opacity((1 - t) * (0.2 + 0.5 * strength))), lineWidth: 2)
                    }
                }

                // Housing.
                context.fill(circle(radius * 1.04), with: .color(.black.opacity(0.7)))
                context.stroke(circle(radius * 1.04), with: .color(tint.opacity(0.9)), lineWidth: 4)

                // Blades.
                var rotor = context
                rotor.translateBy(x: center.x, y: center.y)
                rotor.rotate(by: .degrees(frame.angle))
                let blade = Self.blade(radius)
                for index in 0..<7 {
                    var one = rotor
                    one.rotate(by: .degrees(Double(index) * 360 / 7))
                    one.fill(blade, with: .linearGradient(Gradient(colors: [tint.opacity(0.35), tint]),
                                                          startPoint: .zero, endPoint: CGPoint(x: radius, y: 0)))
                }

                // Hub.
                context.fill(circle(radius * 0.25), with: .color(Color(hex: 0x050B0C)))
                context.stroke(circle(radius * 0.25), with: .color(tint), lineWidth: 3)
                context.fill(circle(radius * 0.07), with: .color(tint))
            }
            .shadow(color: tint.opacity(0.5 * min(frame.speed, 1)), radius: 16)
        }
    }

    private static func blade(_ radius: CGFloat) -> Path {
        func point(_ distance: CGFloat, _ degrees: Double) -> CGPoint {
            let angle = degrees * .pi / 180
            return CGPoint(x: radius * distance * cos(angle), y: radius * distance * sin(angle))
        }
        return Path { path in
            path.move(to: point(0.22, -16))
            path.addQuadCurve(to: point(0.93, -6), control: point(0.62, -36))
            path.addQuadCurve(to: point(0.91, 28), control: point(1.02, 11))
            path.addQuadCurve(to: point(0.22, 24), control: point(0.52, 8))
            path.closeSubpath()
        }
    }

    /// Keeps the angle continuous while the speed eases towards its new value.
    private final class Motor {
        private var angle = 0.0
        private var speed = 0.0
        private var air = 0.0
        private var last: Date?

        func advance(to date: Date, target: Double) -> (angle: Double, speed: Double, air: Double) {
            let elapsed = last.map { min(max(date.timeIntervalSince($0), 0), 0.1) } ?? 0
            last = date
            speed += (target - speed) * min(1, elapsed * 1.6)
            if target == 0 && speed < 0.01 { speed = 0 }
            angle = (angle + speed * 360 * elapsed).truncatingRemainder(dividingBy: 360)
            air = (air + (0.25 + speed * 0.4) * elapsed).truncatingRemainder(dividingBy: 1)
            return (angle, speed, air)
        }
    }
}
