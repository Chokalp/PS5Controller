import SwiftUI
import UniformTypeIdentifiers

/// Build a list of ELF files, drag them into the order you want, and send them all
/// to the PS5 one after another.
struct AutoloaderScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    @EnvironmentObject private var loader: Autoloader
    var onClose: () -> Void

    @State private var showPicker = false

    private let elfType = UTType(filenameExtension: "elf") ?? .data
    @FocusState private var typingSeconds: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if loader.items.isEmpty {
                        Text("No files yet. Add the ELFs you want to run.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(loader.items.enumerated()), id: \.element.id) { index, item in
                        if item.kind == .pause {
                            pauseRow(item)
                        } else {
                            row(item, number: loader.items[...index].filter { $0.kind == .file }.count)
                        }
                    }
                    .onMove { loader.move(from: $0, to: $1) }
                    .onDelete { loader.remove(at: $0) }
                    .moveDisabled(loader.isRunning)
                    .deleteDisabled(loader.isRunning)
                } header: {
                    Text("Run order")
                } footer: {
                    Text("Runs top to bottom. Drag ≡ to reorder, tap − to remove. A time delay waits that many seconds before the next step, so put one at the top to delay the start.")
                }

                Section {
                    Button {
                        showPicker = true
                    } label: {
                        Label("Add ELF files…", systemImage: "plus")
                    }
                    .disabled(loader.isRunning)

                    Button {
                        loader.addPause(atStart: true)
                    } label: {
                        Label("Add time delay at the start", systemImage: "timer")
                    }
                    .disabled(loader.isRunning)
                    .accessibilityIdentifier("addDelayStart")

                    Button {
                        loader.addPause(atStart: false)
                    } label: {
                        Label("Add time delay at the end", systemImage: "timer")
                    }
                    .disabled(loader.isRunning)
                    .accessibilityIdentifier("addDelayEnd")
                }

                Section {
                    if loader.isRunning {
                        Button(role: .destructive) {
                            loader.stop()
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                    } else {
                        Button {
                            Haptics.tap()
                            loader.run(using: link)
                        } label: {
                            Label("Run all", systemImage: "play.fill").bold()
                        }
                        .disabled(loader.fileCount == 0 || link.consoleIP.isEmpty)
                    }

                    if let message = loader.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(link.consoleIP.isEmpty
                         ? "No PS5 selected. Use Scan Network first."
                         : "Sends to \(link.consoleIP):9021. Keep the app open until it finishes.")
                }
            }
            .environment(\.editMode, .constant(.active))    // drag handles always visible
            .navigationTitle("Autoloader")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typingSeconds = false }.bold()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onClose).bold()
                }
            }
        }
        .tint(.hackCyan)
        .padding(.top, 44)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [elfType, .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls): loader.add(urls)
            case let .failure(error): loader.report(error.localizedDescription)
            }
        }
    }

    private func row(_ item: AutoloadItem, number: Int) -> some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.hackCyan)
                .frame(minWidth: 20)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let step = loader.steps[item.id] {
                    status(step)
                }
            }
        }
    }

    /// A time delay: type how many seconds to wait.
    private func pauseRow(_ item: AutoloadItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "timer")
                .foregroundStyle(.orange)
                .frame(minWidth: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text("Time delay")
                if let step = loader.steps[item.id] {
                    switch step {
                    case let .waiting(seconds):
                        Label("Waiting… \(seconds)s left", systemImage: "hourglass")
                            .font(.caption).foregroundStyle(.yellow)
                    case .sent:
                        Label("Done", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green)
                    default:
                        EmptyView()
                    }
                }
            }

            Spacer()

            TextField("0", text: Binding(
                get: { String(item.seconds) },
                set: { loader.setSeconds(Int($0.filter(\.isNumber)) ?? 0, for: item.id) }
            ))
            .keyboardType(.numberPad)
            .focused($typingSeconds)
            // Tapping selects the whole number, so typing replaces it.
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                (note.object as? UITextField)?.selectAll(nil)
            }
            .multilineTextAlignment(.center)
            .font(.system(.body, design: .monospaced).bold())
            .frame(width: 64)
            .padding(.vertical, 6)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .disabled(loader.isRunning)
            .accessibilityLabel("Seconds to wait")
            .accessibilityIdentifier("delaySeconds")

            Text("sec").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func status(_ step: Autoloader.Step) -> some View {
        Group {
            switch step {
            case .sending:
                Label("Sending…", systemImage: "arrow.up.circle").foregroundStyle(.yellow)
            case let .waiting(seconds):
                Label("Sent. Next in \(seconds)s", systemImage: "hourglass").foregroundStyle(.yellow)
            case .sent:
                Label("Sent", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Label("Failed", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            }
        }
        .font(.caption)
    }
}
