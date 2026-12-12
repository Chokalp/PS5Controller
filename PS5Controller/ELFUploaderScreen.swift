import SwiftUI
import UniformTypeIdentifiers

/// Picks an ELF file (from Files/iCloud) and sends it straight to the PS5's ELF
/// loader (port 9021). Works with any ELF — the bundled Remote payload, or anything
/// else you've copied onto the phone.
struct ELFUploaderScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    var onClose: () -> Void

    @State private var ipField = ""
    @State private var pickedURL: URL?
    @State private var showPicker = false
    @State private var message: String?
    @State private var sending = false

    private let elfType = UTType(filenameExtension: "elf") ?? .data

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Status", link.statusText)
                    TextField("PS5 IP, e.g. 192.168.1.50", text: $ipField)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Use this PS5 IP") {
                        link.select(ipField)
                    }
                    .disabled(ipField.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("PS5")
                } footer: {
                    Text("Start the ELF loader on the PS5 first (port 9021). Use Scan Network if you don't know the IP.")
                }

                Section {
                    Button {
                        showPicker = true
                    } label: {
                        Label(pickedURL?.lastPathComponent ?? "Choose ELF file…", systemImage: "doc.badge.plus")
                    }

                    Button {
                        Task { await sendClientPayload() }
                    } label: {
                        Label("Send bundled ps5-client.elf (Remote payload)", systemImage: "gamecontroller")
                    }
                    .disabled(!link.hasClientPayload)

                    Button {
                        Task { await send() }
                    } label: {
                        HStack {
                            Text("Send to PS5")
                            if sending { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(pickedURL == nil || link.consoleIP.isEmpty || sending)

                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Upload")
                } footer: {
                    Text(link.hasClientPayload
                         ? "Loading ps5-client.elf lets the PS5 Remote screen control the console."
                         : "Add ps5-client.elf to the Xcode target to enable the Remote payload button.")
                }
            }
            .navigationTitle("ELF Uploader")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onClose).bold()
                }
            }
        }
        .padding(.top, 44)
        .onAppear { ipField = link.consoleIP }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [elfType, .data]) { result in
            switch result {
            case let .success(url): pickedURL = url
            case let .failure(error): message = error.localizedDescription
            }
        }
    }

    private func send() async {
        guard let url = pickedURL else { return }
        sending = true
        defer { sending = false }
        let result = await link.uploadELF(fileURL: url)
        if result.ok {
            Haptics.success()
            message = "Sent. Check the PS5."
        } else {
            Haptics.error()
            message = result.error ?? "Something went wrong"
        }
    }

    private func sendClientPayload() async {
        sending = true
        defer { sending = false }
        let result = await link.deployClientPayload()
        if result.ok {
            Haptics.success()
            message = "Sent. The PS5 should connect to Remote in a few seconds."
        } else {
            Haptics.error()
            message = result.error ?? "Something went wrong"
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}
