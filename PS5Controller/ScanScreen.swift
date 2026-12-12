import SwiftUI

/// Two ways to find your PS5: auto detect on the Wi-Fi, or ping an address you type.
/// Either way you're asked to confirm before it connects.
struct ScanScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    var onClose: () -> Void

    @State private var ipField = ""
    @State private var pinging = false
    @State private var pingResult: DetectedDevice?
    @State private var pending: DetectedDevice?     // waiting for "Connect?" to be answered
    @State private var confirming = false
    @FocusState private var typing: Bool

    private var typedIP: String { ipField.trimmingCharacters(in: .whitespaces) }
    private var typedIPIsValid: Bool {
        let parts = typedIP.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                autoDetectSection
                if link.hasScanned || link.scanError != nil {
                    detectedSection
                }
                pingSection

                if !link.consoleIP.isEmpty {
                    Section("Selected PS5") {
                        HStack {
                            Text(link.consoleName ?? link.consoleIP)
                            Spacer()
                            Text(link.statusText).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Scan Network")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onClose).bold()
                }
            }
        }
        .tint(.hackCyan)
        .padding(.top, 44)
        .alert(pending?.loaderRunning == false ? "ELF loader not running" : "Connect to this PS5?",
               isPresented: $confirming, presenting: pending) { device in
            Button(device.loaderRunning ? "Connect" : "Connect Anyway") {
                Haptics.success()
                link.select(device.ip)
            }
            Button(device.loaderRunning ? "Cancel" : "OK", role: .cancel) {}
        } message: { device in
            if device.loaderRunning {
                Text("\(device.title) at \(device.ip)\n\(device.summary).")
            } else {
                Text("\(device.title) at \(device.ip)\n\n"
                     + (device.inRestMode ? "It's in rest mode, so turn it on. " : "")
                     + "You need to jailbreak your PS5 first, then try to connect here and it should work.")
            }
        }
    }

    // MARK: auto detect

    private var autoDetectSection: some View {
        Section {
            Button {
                Haptics.tap()
                typing = false
                Task { await link.scan() }
            } label: {
                HStack {
                    Label(link.scanProgress.map { "Searching… \($0)%" } ?? "Auto Detect PS5",
                          systemImage: "dot.radiowaves.left.and.right")
                    if link.scanProgress != nil {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(link.scanProgress != nil)
        } header: {
            Text("Auto detect")
        } footer: {
            Text("Searches your Wi-Fi. Nothing connects until you confirm.")
        }
    }

    private var detectedSection: some View {
        Section {
            if let error = link.scanError {
                Text(error).foregroundStyle(.red)
            } else if link.foundDevices.isEmpty && link.scanProgress == nil {
                Text("No PS5 found.").foregroundStyle(.secondary)
            }
            ForEach(link.foundDevices) { device in
                deviceRow(device)
            }
        } header: {
            Text("Detected devices")
        } footer: {
            if link.foundDevices.isEmpty {
                Text("Check the PS5 is on and on the same Wi-Fi, and that Local Network is allowed for this app in Settings. Or ping its IP below.")
            } else {
                Text("Tap the one you want to connect to.")
            }
        }
    }

    private func deviceRow(_ device: DetectedDevice) -> some View {
        Button {
            Haptics.tap()
            ask(device)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "gamecontroller.fill")
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.title).foregroundStyle(.primary)
                    Text(device.ip)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(device.summary)
                        .font(.caption)
                        .foregroundStyle(device.loaderRunning ? .green : .orange)
                }
                Spacer()
                if device.ip == link.consoleIP {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Text("Connect").font(.subheadline.bold())
                }
            }
        }
        .accessibilityIdentifier("device-\(device.ip)")
    }

    // MARK: manual ping

    private var pingSection: some View {
        Section {
            TextField("PS5 IP, e.g. 192.168.1.50", text: $ipField)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($typing)
                .onSubmit { if typedIPIsValid { Task { await ping() } } }
                .accessibilityIdentifier("pingField")

            Button {
                Haptics.tap()
                Task { await ping() }
            } label: {
                HStack {
                    Label(pinging ? "Pinging…" : "Ping", systemImage: "wave.3.right")
                    if pinging {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(!typedIPIsValid || pinging)

            if let result = pingResult {
                pingRow(result)
            }
        } header: {
            Text("Manual ping")
        } footer: {
            Text("Find the IP on the PS5 under Settings → Network → Connection Status.")
        }
    }

    @ViewBuilder
    private func pingRow(_ result: DetectedDevice) -> some View {
        if result.connectable {
            deviceRow(result)
        } else if result.answered {
            Label("Something answered at \(result.ip), but it doesn't look like a PS5.",
                  systemImage: "questionmark.circle")
                .foregroundStyle(.orange)
        } else {
            Label("No answer from \(result.ip).", systemImage: "xmark.circle")
                .foregroundStyle(.red)
        }
    }

    private func ping() async {
        guard typedIPIsValid, !pinging else { return }
        typing = false
        pinging = true
        pingResult = nil
        let result = await link.ping(typedIP)
        pinging = false
        pingResult = result
        if result.connectable {
            ask(result)
        } else {
            Haptics.error()
        }
    }

    private func ask(_ device: DetectedDevice) {
        pending = device
        confirming = true
    }
}
