import SwiftUI

/// Covers the controller until the remote service (ps5-client.elf) on the PS5 has
/// connected, and offers to start it if it isn't running.
struct RemoteGate: View {
    @EnvironmentObject private var link: ConsoleLink
    var onClose: () -> Void

    private enum Stage: Equatable {
        case checking
        case inactive
        case starting
        case failed(String)
    }

    @State private var stage = Stage.checking
    @State private var ask = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.9).ignoresSafeArea()

            VStack(spacing: 16) {
                if link.consoleIP.isEmpty {
                    message("No PS5 selected", "Use Scan Network first, then come back to Remote.")
                } else {
                    switch stage {
                    case .checking:
                        ProgressView()
                        message("Checking the remote service…", "Looking for it on \(link.consoleIP).")
                    case .inactive:
                        message("Remote service is inactive", "It needs to be started on your PS5 first.")
                        startButton("Start Remote Service")
                    case .starting:
                        ProgressView()
                        message("Starting the remote service…", "This can take a few seconds.")
                    case let .failed(reason):
                        message("Couldn't start Remote", reason)
                        startButton("Try Again")
                    }
                }
                Button("Close", action: onClose)
                    .padding(.top, 4)
                    .accessibilityIdentifier("remoteClose")
            }
            .padding(32)
        }
        .tint(.hackCyan)
        .task {
            guard !link.consoleIP.isEmpty else { return }
            // If the service is already running it connects by itself within a few seconds.
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, !link.isLinked, stage == .checking else { return }
            stage = .inactive
            ask = true
        }
        .alert("Do you want to use Remote?", isPresented: $ask) {
            Button("Start Remote") { Task { await start() } }
            Button("Not Now", role: .cancel, action: onClose)
        } message: {
            Text("We need to start the remote service on your PS5 (ps5-client.elf) to enable the remote emulator.")
        }
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title3.bold())
            Text(detail).foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
    }

    private func startButton(_ title: String) -> some View {
        Button(title) { Task { await start() } }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
    }

    /// Sends ps5-client.elf, then waits for it to connect back. When it does, the
    /// controller screen removes this cover.
    private func start() async {
        stage = .starting
        let result = await link.deployClientPayload()
        guard result.ok else {
            stage = .failed("\(result.error ?? "Couldn't send it.") Make sure the ELF loader is running on the PS5.")
            return
        }
        try? await Task.sleep(for: .seconds(20))
        if !link.isLinked {
            stage = .failed("It was sent, but the PS5 hasn't connected back. Check that your phone and PS5 are on the same Wi-Fi.")
        }
    }
}
