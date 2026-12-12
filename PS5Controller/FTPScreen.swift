import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Browse and manage the selected PS5's files over FTP. Touch and hold an item for its
/// options. If the server isn't running, offers to send ftp-server.elf first.
struct FTPScreen: View {
    @EnvironmentObject private var link: ConsoleLink
    @EnvironmentObject private var ftp: FTPBrowser
    var onClose: () -> Void

    private enum Picking { case payload, upload }

    private enum Panel: Identifiable {
        case view(FTPItem), info(FTPItem)
        var id: String {
            switch self {
            case let .view(item): "view " + item.path
            case let .info(item): "info " + item.path
            }
        }
    }

    private enum Sort: String, CaseIterable {
        case name = "Name", size = "Size", kind = "Kind"
    }

    private static let places: [(title: String, symbol: String, path: String)] = [
        ("Root", "internaldrive", "/"),
        ("Data", "tray.full", "/data"),
        ("USB", "externaldrive", "/mnt/usb0"),
        ("Extended", "externaldrive.badge.plus", "/mnt/ext0"),
        ("Games", "gamecontroller", "/user/app"),
        ("Users", "person.2", "/user/home"),
    ]

    @State private var showSettings = false
    @State private var askToSend = false
    @State private var picking = Picking.upload
    @State private var showPicker = false
    @State private var fileToReplace: URL?
    @State private var panel: Panel?
    @State private var downloadAfterPanel: FTPItem?
    @State private var itemToRename: FTPItem?
    @State private var itemToDelete: FTPItem?
    @State private var askFolderName = false
    @State private var typedName = ""
    @State private var search = ""
    @AppStorage("ftpSort") private var sort = Sort.name
    @AppStorage("ftpShowHidden") private var showHidden = true

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("FTP")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("FTP settings")
                        .disabled(ftp.transferName != nil)
                    }
                    if ftp.phase == .ready {
                        ToolbarItem(placement: .topBarTrailing) { viewMenu }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", action: onClose).bold()
                    }
                }
        }
        .tint(.hackCyan)
        .padding(.top, 44)
        .task { await ftp.connect(selectedIP: link.consoleIP) }
        .onChange(of: ftp.phase) { old, new in
            if old == .checking && new == .notRunning { askToSend = true }
        }
        .onChange(of: ftp.path) { search = "" }
        .alert("FTP isn't running", isPresented: $askToSend) {
            Button("Send") { sendServer() }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Do you want to send \(ftp.payloadName) to \(ftp.host) to start using FTP?"
                 + (ftp.hasPayload ? "" : " You'll be asked to choose the file."))
        }
        .sheet(isPresented: $showSettings) {
            FTPSettingsSheet(selectedIP: link.consoleIP, host: ftp.host, port: String(ftp.port),
                             username: ftp.username, password: ftp.password) { host, port, user, password in
                ftp.saveSettings(host: host, port: port, username: user, password: password)
                Task { await ftp.connect(selectedIP: link.consoleIP) }
            }
        }
        .sheet(item: $panel, onDismiss: {
            // Start the download only once the sheet is gone, so the save dialog can appear.
            if let item = downloadAfterPanel { ftp.download(item) }
            downloadAfterPanel = nil
        }) { panel in
            switch panel {
            case let .view(item):
                FTPViewer(item: item) {
                    downloadAfterPanel = item
                    self.panel = nil
                }
                .environmentObject(ftp)
            case let .info(item):
                FTPInfoSheet(item: item).environmentObject(ftp)
            }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.data]) { result in
            guard case let .success(url) = result else { return }
            switch picking {
            case .payload:
                if ftp.importPayload(url) { Task { await ftp.startServer(using: link) } }
            case .upload:
                if ftp.entries.contains(where: { $0.name == url.lastPathComponent }) {
                    fileToReplace = url
                } else {
                    ftp.upload(url)
                }
            }
        }
        .fileMover(isPresented: Binding(get: { ftp.downloaded != nil },
                                        set: { if !$0 { ftp.downloaded = nil } }),
                   file: ftp.downloaded) { result in
            if case .success = result { ftp.notice = "Saved." }
        }
    }

    // MARK: states

    @ViewBuilder
    private var content: some View {
        switch ftp.phase {
        case .needsHost:
            message("No PS5 selected", "Use Scan Network first, or enter an IP in Settings.", symbol: "gamecontroller") {
                Button("Open Settings") { showSettings = true }
            }
        case .checking:
            ProgressView("Checking FTP on \(ftp.host)…")
        case .starting:
            ProgressView("Starting the FTP server…")
        case .notRunning:
            message("FTP isn't running", ftp.notice ?? "Nothing is listening on \(ftp.host):\(ftp.port).",
                    symbol: "bolt.horizontal.circle") {
                Button("Send \(ftp.payloadName)") { sendServer() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                if ftp.hasPayload {
                    Button("Choose a different file") { pick(.payload) }
                }
                Button("Check Again") { reconnect() }
            }
        case let .failed(reason):
            message("Couldn't connect", reason, symbol: "exclamationmark.triangle") {
                Button("Try Again") { reconnect() }
                Button("Open Settings") { showSettings = true }
            }
        case .ready:
            browser
        }
    }

    private func message(_ title: String, _ detail: String, symbol: String,
                         @ViewBuilder buttons: () -> some View) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 48))
                .foregroundStyle(Color.hackCyan)
            Text(title).font(.title3.bold())
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            buttons()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: browser

    private var shown: [FTPEntry] {
        let matching = ftp.entries.filter {
            (showHidden || !$0.name.hasPrefix("."))
                && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
        }
        return matching.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            if sort == .size && a.size != b.size && !a.isFolder { return a.size > b.size }
            if sort == .kind && a.kindName != b.kindName { return a.kindName < b.kindName }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private var browser: some View {
        List {
            Section {
                statusCard
                actionBar
                placesBar
            }

            if ftp.clipboard != nil || ftp.notice != nil {
                Section {
                    if let held = ftp.clipboard { pasteBar(held) }
                    if let notice = ftp.notice {
                        Label(notice, systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("ftpNotice")
                    }
                }
            }

            Section {
                if shown.isEmpty {
                    Text(search.isEmpty ? "This folder is empty." : "Nothing matches “\(search)”.")
                        .foregroundStyle(.secondary)
                }
                ForEach(shown) { entry in
                    row(ftp.item(entry))
                }
            } header: {
                breadcrumbs
            } footer: {
                Text("Touch and hold an item for more options.")
            }
        }
        .listSectionSpacing(12)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search this folder")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .refreshable { await ftp.load(ftp.path) }
        .disabled(ftp.transferName != nil)
        .overlay(alignment: .bottom) { transferBanner }
        .alert("Rename", isPresented: Binding(get: { itemToRename != nil },
                                              set: { if !$0 { itemToRename = nil } }),
               presenting: itemToRename) { item in
            TextField("Name", text: $typedName)
            Button("Rename") { ftp.rename(item, to: typedName) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.isSystem ? "This is part of the PS5's system. Renaming it can stop the console working."
                               : "Enter a new name for \(item.name).")
        }
        .alert("New Folder", isPresented: $askFolderName) {
            TextField("Folder name", text: $typedName)
            Button("Create") { ftp.makeFolder(named: typedName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It will be created in \(ftp.path)")
        }
        .alert("Delete “\(itemToDelete?.name ?? "")”?",
               isPresented: Binding(get: { itemToDelete != nil },
                                    set: { if !$0 { itemToDelete = nil } }),
               presenting: itemToDelete) { item in
            Button("Delete", role: .destructive) { ftp.delete(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text((item.entry.isFolder ? "The folder and everything inside it will be deleted from your PS5. "
                                      : "It will be deleted from your PS5. ")
                 + "This can't be undone."
                 + (item.isSystem ? "\n\nWarning: this is part of the PS5's system. Deleting it can brick the console." : ""))
        }
        .confirmationDialog("A file with that name is already there.",
                            isPresented: Binding(get: { fileToReplace != nil },
                                                 set: { if !$0 { fileToReplace = nil } }),
                            titleVisibility: .visible, presenting: fileToReplace) { url in
            Button("Replace \(url.lastPathComponent)", role: .destructive) { ftp.upload(url) }
        }
    }

    private var statusCard: some View {
        let files = ftp.entries.filter { !$0.isFolder }
        let bytes = files.reduce(Int64(0)) { $0 + $1.size }
        let folders = ftp.entries.count - files.count
        return HStack(spacing: 10) {
            Circle().fill(.green).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(ftp.host):\(ftp.port)")
                    .font(.system(.subheadline, design: .monospaced).bold())
                Text("^[\(folders) folder](inflect: true) · ^[\(files.count) file](inflect: true) · \(bytes.formatted(.byteCount(style: .file, spellsOutZero: false)))")
                    .font(.caption)
                    .foregroundStyle(Color.hackCyan)
            }
            Spacer()
            if ftp.loading {
                ProgressView()
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "person.fill")
                    Text(ftp.username).lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private var actionBar: some View {
        HStack {
            barButton("Up", "arrow.up") { Task { await ftp.goUp() } }
                .disabled(ftp.path == "/")
            barButton("New Folder", "folder.badge.plus") {
                typedName = ""
                askFolderName = true
            }
            barButton("Upload", "square.and.arrow.up") { pick(.upload) }
            barButton("Refresh", "arrow.clockwise") { Task { await ftp.load(ftp.path) } }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private func barButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).frame(height: 20)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
    }

    private var placesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.places, id: \.path) { place in
                    Button {
                        Task { await ftp.load(place.path) }
                    } label: {
                        Label(place.title, systemImage: place.symbol)
                            .font(.caption.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .foregroundStyle(ftp.path == place.path ? .black : Color.hackCyan)
                            .background(ftp.path == place.path ? Color.hackCyan : Color.hackCyan.opacity(0.15),
                                        in: Capsule())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("place-\(place.title)")
                }
            }
        }
    }

    private var breadcrumbs: some View {
        let parts = ftp.path.split(separator: "/").map(String.init)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                crumb("PS5", "/", current: parts.isEmpty)
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    Image(systemName: "chevron.right").font(.caption2)
                    crumb(part, "/" + parts[...index].joined(separator: "/"), current: index == parts.count - 1)
                }
            }
        }
        .defaultScrollAnchor(.trailing, for: .initialOffset)
        .id(ftp.path)
        .textCase(nil)
    }

    private func crumb(_ title: String, _ path: String, current: Bool) -> some View {
        Button(title) { Task { await ftp.load(path) } }
            .font(.system(.footnote, design: .monospaced).weight(current ? .bold : .regular))
            .foregroundStyle(current ? .primary : Color.hackCyan)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("crumb-\(title)")
    }

    private func pasteBar(_ held: FTPBrowser.Clipboard) -> some View {
        HStack(spacing: 10) {
            Image(systemName: held.isMove ? "scissors" : "doc.on.doc")
                .foregroundStyle(Color.hackCyan)
            VStack(alignment: .leading, spacing: 2) {
                Text(held.item.name).lineLimit(1).truncationMode(.middle)
                Text(held.isMove ? "Ready to move. Open a folder." : "Copied. Open a folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(held.isMove ? "Move Here" : "Paste Here") { ftp.paste() }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
            Button {
                ftp.clearClipboard()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Clear clipboard")
        }
    }

    private func row(_ item: FTPItem) -> some View {
        let entry = item.entry
        return Button {
            if entry.isFolder {
                Task { await ftp.load(item.path) }
            } else {
                panel = entry.isSpecial ? .info(item) : .view(item)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.symbol)
                    .font(.title3)
                    .foregroundStyle(entry.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if item.isProtected {
                    Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                }
                if entry.isFolder {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .contextMenu { menu(item) }
        .accessibilityIdentifier("ftp-\(entry.name)")
    }

    private func subtitle(_ item: FTPItem) -> String {
        let entry = item.entry
        let what = entry.isFolder
            ? FTPEntry.folderHints[item.path] ?? "Folder"
            : "\(entry.size.formatted(.byteCount(style: .file))) · \(entry.kindName)"
        return entry.changed.isEmpty ? what : "\(what) · \(entry.changed)"
    }

    /// The touch-and-hold menu.
    @ViewBuilder
    private func menu(_ item: FTPItem) -> some View {
        let entry = item.entry
        Section {
            if entry.isFolder {
                Button("Open", systemImage: "folder") { Task { await ftp.load(item.path) } }
            } else if !entry.isSpecial {
                Button("View", systemImage: "eye") { panel = .view(item) }
                Button("Download", systemImage: "arrow.down.circle") { ftp.download(item) }
            }
            Button("Get Info", systemImage: "info.circle") { panel = .info(item) }
        }
        Section {
            if !item.isProtected {
                Button("Rename", systemImage: "pencil") {
                    typedName = item.name
                    itemToRename = item
                }
                if !entry.isSpecial {
                    Button("Duplicate", systemImage: "plus.square.on.square") { ftp.duplicate(item) }
                }
            }
            if !entry.isSpecial {
                Button("Copy", systemImage: "doc.on.doc") { ftp.hold(item, toMove: false) }
            }
            if !item.isProtected {
                Button("Move", systemImage: "scissors") { ftp.hold(item, toMove: true) }
            }
            Button("Copy Path", systemImage: "link") {
                UIPasteboard.general.string = item.path
                ftp.notice = "Path copied."
            }
        }
        if !item.isProtected {
            Section {
                Button("Delete", systemImage: "trash", role: .destructive) { itemToDelete = item }
            }
        }
    }

    private var viewMenu: some View {
        Menu {
            Picker("Sort by", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Show Hidden Files", isOn: $showHidden)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort and filter")
    }

    @ViewBuilder
    private var transferBanner: some View {
        if let name = ftp.transferName {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    if !ftp.transferDetail.isEmpty {
                        Text(ftp.transferDetail).font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                    if ftp.transferTotal > 0 {
                        ProgressView(value: Double(min(ftp.transferred, ftp.transferTotal)),
                                     total: Double(ftp.transferTotal))
                        Text("\(ftp.transferred.formatted(.byteCount(style: .file))) of \(ftp.transferTotal.formatted(.byteCount(style: .file)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if ftp.transferred > 0 {
                        Text(ftp.transferred.formatted(.byteCount(style: .file)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Cancel") { ftp.cancelTransfer() }
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
    }

    // MARK: actions

    private func reconnect() {
        Task { await ftp.connect(selectedIP: link.consoleIP) }
    }

    private func sendServer() {
        if ftp.hasPayload {
            Task { await ftp.startServer(using: link) }
        } else {
            pick(.payload)
        }
    }

    private func pick(_ what: Picking) {
        picking = what
        showPicker = true
    }
}
