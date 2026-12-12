import SwiftUI
import UIKit
import QuickLook

// MARK: - What kind of file is it?

extension FTPEntry {
    private enum Kind {
        case program, package, image, media, document, text, archive, database, other
    }

    private var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    private var kind: Kind {
        switch fileExtension {
        case "elf", "self", "bin", "prx", "sprx": .program
        case "pkg", "fpkg": .package
        case "png", "jpg", "jpeg", "gif", "bmp", "heic", "webp": .image
        case "mp4", "mov", "m4v", "mp3", "m4a", "wav": .media
        case "pdf": .document
        case "txt", "log", "json", "xml", "ini", "cfg", "conf", "md", "sh", "py", "js", "html", "css", "csv",
             "yml", "yaml", "toml", "lua", "sfx": .text
        case "zip", "7z", "rar", "tar", "gz": .archive
        case "db", "sqlite": .database
        default: .other
        }
    }

    var isImage: Bool { kind == .image }
    /// Things the built-in previewer can play or page through.
    var isMedia: Bool { kind == .media || kind == .document }

    var kindName: String {
        if isFolder { return isLink ? "Shortcut" : "Folder" }
        if isSpecial { return "Device" }
        return switch kind {
        case .program: "Program"
        case .package: "Package"
        case .image: "Image"
        case .media: "Media"
        case .document: "PDF"
        case .text: "Text"
        case .archive: "Archive"
        case .database: "Database"
        case .other: fileExtension.isEmpty ? "File" : "\(fileExtension.uppercased()) file"
        }
    }

    var symbol: String {
        if isFolder { return isLink ? "folder.badge.questionmark" : "folder.fill" }
        if isSpecial { return "gearshape.2" }
        return switch kind {
        case .program: "cpu"
        case .package: "shippingbox.fill"
        case .image: "photo"
        case .media: "play.rectangle"
        case .document: "doc.richtext"
        case .text: "doc.text"
        case .archive: "doc.zipper"
        case .database: "cylinder.split.1x2"
        case .other: "doc"
        }
    }

    var tint: Color {
        if isFolder { return .hackCyan }
        return switch kind {
        case .program: .green
        case .package: .orange
        case .image, .media: .pink
        case .document, .text: .yellow
        case .archive, .database: .purple
        case .other: .secondary
        }
    }

    /// A few words about well-known PS5 folders.
    static let folderHints = [
        "/data": "Homebrew and payload files",
        "/mnt": "Mounted drives",
        "/mnt/usb0": "USB drive",
        "/mnt/ext0": "Extended storage",
        "/user": "Games, saves and users",
        "/user/app": "Installed games",
        "/user/home": "User profiles",
        "/system": "System software",
        "/system_ex": "System software",
        "/system_data": "System data",
        "/preinst": "Preinstalled content",
        "/dev": "Hardware devices",
    ]
}

// MARK: - Viewer

/// Shows what's in a file: text, a picture, media, or the raw bytes.
struct FTPViewer: View {
    @EnvironmentObject private var ftp: FTPBrowser
    @Environment(\.dismiss) private var dismiss
    let item: FTPItem
    var onDownload: () -> Void

    private enum Content {
        case loading
        case lines([String], note: String?)
        case image(UIImage)
        case media(URL)
        case failed(String)
    }

    @State private var content = Content.loading
    @State private var quickLook: URL?

    var body: some View {
        NavigationStack {
            Group {
                switch content {
                case .loading:
                    ProgressView("Opening \(item.name)…")
                case let .lines(lines, note):
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if let note {
                                Text(note).font(.footnote).foregroundStyle(.orange).padding(.bottom, 8)
                            }
                            ForEach(lines.indices, id: \.self) { index in
                                Text(verbatim: lines[index].isEmpty ? " " : lines[index])
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                case let .image(image):
                    Image(uiImage: image).resizable().scaledToFit().padding()
                case let .media(url):
                    Button("Open Preview", systemImage: "play.circle") { quickLook = url }
                        .font(.title3)
                case let .failed(reason):
                    ContentUnavailableView("Couldn't open it", systemImage: "exclamationmark.triangle",
                                           description: Text(reason))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Download", action: onDownload)
                }
            }
            .quickLookPreview($quickLook)
        }
        .tint(.hackCyan)
        .task { await load() }
    }

    private func load() async {
        let size = item.entry.size
        do {
            if item.entry.isImage && size < 25_000_000 {
                let url = try await ftp.fetch(item)
                if let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) {
                    content = .image(image)
                    return
                }
            }
            if item.entry.isMedia && size < 100_000_000 {
                let url = try await ftp.fetch(item)
                content = .media(url)
                quickLook = url
                return
            }
            let (data, complete) = try await ftp.preview(item, limit: 100_000)
            if data.isEmpty {
                content = .lines([], note: "This file is empty.")
            } else if Self.looksLikeText(data) {
                content = .lines(Self.textLines(data),
                                 note: complete ? nil : "Showing the first 100 KB.")
            } else {
                let isELF = data.starts(with: [0x7F, 0x45, 0x4C, 0x46])
                let what = isELF ? "This is an ELF program." : "This isn't a text file."
                content = .lines(Self.hexLines(data.prefix(4096)),
                                 note: "\(what) Showing its first bytes.")
            }
        } catch {
            content = .failed(error.localizedDescription)
        }
    }

    private static func looksLikeText(_ data: Data) -> Bool {
        let sample = data.prefix(4096)
        guard !sample.contains(0) else { return false }
        let odd = sample.filter { $0 < 32 && ![9, 10, 12, 13, 27].contains($0) }.count
        return odd * 20 < sample.count
    }

    /// Very long lines are cut into pieces so scrolling stays smooth.
    private static func textLines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .flatMap { line -> [String] in
                guard line.count > 500 else { return [String(line)] }
                var rest = line
                var pieces: [String] = []
                while !rest.isEmpty {
                    pieces.append(String(rest.prefix(500)))
                    rest = rest.dropFirst(500)
                }
                return pieces
            }
    }

    /// `0000  7F 45 4C 46 02 01 01 09  .ELF....`
    private static func hexLines(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 8).map { start in
            let row = bytes[start..<min(start + 8, bytes.count)]
            let hex = row.map { String(format: "%02X", $0) }.joined(separator: " ")
            let text = String(row.map { (32..<127).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%04X  ", start) + hex.padding(toLength: 25, withPad: " ", startingAt: 0) + text
        }
    }
}

// MARK: - Get Info

struct FTPInfoSheet: View {
    @EnvironmentObject private var ftp: FTPBrowser
    @Environment(\.dismiss) private var dismiss
    let item: FTPItem

    @State private var inside = "Counting…"
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: item.entry.symbol)
                            .font(.largeTitle)
                            .foregroundStyle(item.entry.tint)
                        Text(item.name).font(.headline)
                    }
                }
                Section {
                    LabeledContent("Kind", value: item.entry.kindName)
                    if item.entry.isFolder {
                        LabeledContent("Contains", value: inside)
                    } else {
                        LabeledContent("Size", value: item.entry.size.formatted(.byteCount(style: .file)))
                        LabeledContent("Bytes", value: item.entry.size.formatted())
                    }
                    LabeledContent("Changed (UTC)", value: item.entry.changed)
                    LabeledContent("Permissions", value: item.entry.permissions)
                }
                Section("Location") {
                    Text(item.path)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy Path", systemImage: copied ? "checkmark" : "link") {
                        UIPasteboard.general.string = item.path
                        copied = true
                    }
                }
                if item.isProtected || item.isSystem {
                    Section {
                        Label(item.isProtected
                              ? "Protected: this can't be renamed, moved or deleted from the app."
                              : "Part of the PS5's system. Changing it can brick the console.",
                              systemImage: item.isProtected ? "lock.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.hackCyan)
        .presentationDetents([.medium, .large])
        .task {
            guard item.entry.isFolder else { return }
            do {
                let entries = try await ftp.contents(of: item)
                let folders = entries.filter(\.isFolder).count
                inside = "\(folders) folders, \(entries.count - folders) files"
            } catch {
                inside = "Couldn't look inside"
            }
        }
    }
}

// MARK: - Settings

struct FTPSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selectedIP: String
    @State var host: String
    @State var port: String
    @State var username: String
    @State var password: String
    var onSave: (String, Int, String, String) -> Void

    private var validPort: Int? {
        guard let number = UInt16(port), number > 0 else { return nil }
        return Int(number)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("IP") {
                        TextField(selectedIP.isEmpty ? "192.168.1.50" : selectedIP, text: $host)
                            .keyboardType(.numbersAndPunctuation)
                            .accessibilityIdentifier("ftpHost")
                    }
                    LabeledContent("Port") {
                        TextField("2121", text: $port)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("ftpPort")
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text(selectedIP.isEmpty
                         ? "No PS5 selected, so type its IP."
                         : "Leave the IP blank to use your selected PS5 (\(selectedIP)).")
                }

                Section {
                    LabeledContent("Username") {
                        TextField("anonymous", text: $username)
                            .accessibilityIdentifier("ftpUsername")
                    }
                    LabeledContent("Password") {
                        SecureField("none", text: $password)
                            .accessibilityIdentifier("ftpPassword")
                    }
                } header: {
                    Text("Login")
                } footer: {
                    Text("Leave as is if your server doesn't need a login.")
                }
            }
            .multilineTextAlignment(.trailing)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("FTP Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let validPort else { return }
                        onSave(host, validPort, username, password)
                        dismiss()
                    }
                    .disabled(validPort == nil)
                }
            }
        }
        .tint(.hackCyan)
    }
}
