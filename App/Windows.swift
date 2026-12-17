import AppKit
import SwiftUI

/// Plain AppKit windows around SwiftUI views: a menu-bar-only app has no window scene to open from the delegate.
@MainActor
enum Windows {
    private static var open: [String: NSWindow] = [:]

    static func show<V: View>(_ id: String, title: String, size: NSSize, resizable: Bool = false, _ content: V) {
        NSApp.activate()
        let root = NSHostingController(rootView: content.environment(\.colorScheme, .dark).tint(Theme.red))
        if let w = open[id] {
            if !w.isVisible { w.contentViewController = root }
            w.makeKeyAndOrderFront(nil)
            return
        }
        let w = NSWindow(contentViewController: root)
        w.title = title
        w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { w.styleMask.insert(.resizable) }
        w.titlebarAppearsTransparent = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(Theme.stage)
        w.isReleasedWhenClosed = false
        w.setContentSize(size)
        w.center()
        w.makeKeyAndOrderFront(nil)
        open[id] = w
    }

    static func close(_ id: String) { open[id]?.close() }

    static func newWriting() {
        show("new", title: "New writing", size: NSSize(width: 460, height: 300), NewWritingView())
    }

    static func proofs() {
        show("proofs", title: "Writing proofs", size: NSSize(width: 640, height: 620), resizable: true, ProofsView())
    }
}

/// Title and folder for a new Pages document; Start writing opens Pages, makes it, saves it and starts the proof.
struct NewWritingView: View {
    static let defaultFolder = NSHomeDirectory() + "/Documents"

    @State private var title = NewWriting.defaultTitle()
    @State private var folder = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "lastFolder") ?? Self.defaultFolder)
    @State private var progress: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("NEW WRITING").glitchHeader()
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                    field("Title") {
                        TextField("Title", text: $title).textFieldStyle(.roundedBorder).onSubmit(start)
                    }
                    field("Folder") {
                        HStack {
                            Text(ProofRecord.shortPath(folder.path)).font(.system(size: 12)).foregroundStyle(Theme.ink)
                                .lineLimit(1).truncationMode(.head)
                            Spacer()
                            Button("Choose...", action: chooseFolder).buttonStyle(PillButton())
                        }
                    }
                }
            }
            if let progress { Text(progress).font(.system(size: 12)).foregroundStyle(Theme.mute) }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Text("Pages opens with a blank document, saved and watched from the first key.")
                    .font(.system(size: 11)).foregroundStyle(Theme.mute)
                Spacer()
                Button("Start writing", action: start)
                    .buttonStyle(PillButton(lit: true, size: 11))
                    .disabled(progress != nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, 22).padding(.top, 34).padding(.bottom, 20)
        .frame(width: 460, height: 300)
        .background(GlitchStage())
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.mute)
            content()
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        UserDefaults.standard.set(url.path, forKey: "lastFolder")
    }

    private func start() {
        guard progress == nil else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            error = "That folder does not exist. Choose another."
            return
        }
        error = nil
        progress = "Starting..."
        UserDefaults.standard.set(folder.path, forKey: "lastFolder")
        Task {
            let failure = await WatchManager.shared.startWriting(title: title, folder: folder) { progress = $0 }
            progress = nil
            if let failure { error = failure } else { Windows.close("new") }
        }
    }
}

/// Every writing proof, newest first: the document, its log, and what the log says.
struct ProofsView: View {
    @ObservedObject private var manager = WatchManager.shared
    @State private var notes: [String: String] = [:]
    @State private var includePhotos = false

    private static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("WRITING PROOFS").glitchHeader()
                Spacer()
                Toggle("Include photos", isOn: $includePhotos)
                    .toggleStyle(.checkbox).font(.system(size: 12)).foregroundStyle(Theme.ink)
                    .help("Export proof copies the camera photos too; their hashes are always in the log")
                Button("New writing...") { Windows.newWriting() }.buttonStyle(PillButton(lit: true))
            }
            ScrollView {
                VStack(spacing: 10) {
                    if manager.proofs.isEmpty {
                        Text("No proofs yet. Start one with New writing, or open a saved document in Pages.")
                            .font(.system(size: 12)).foregroundStyle(Theme.mute).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(manager.proofs.sorted { $0.created > $1.created }) { row($0) }
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 16)
        .frame(minWidth: 520, minHeight: 360)
        .background(GlitchStage())
    }

    private func row(_ r: ProofRecord) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(r.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).glitchSplit(Theme.ink)
                    Spacer()
                    Chip(text: r.status == .watching ? "Watching" : "Ended",
                         colour: r.status == .watching ? Theme.blue : Theme.mute, tinted: r.status == .watching)
                }
                Text(r.documentPath.isEmpty ? "Never saved" : ProofRecord.shortPath(r.documentPath))
                    .font(.system(size: 11)).foregroundStyle(Theme.mute).lineLimit(1).truncationMode(.middle)
                Text(stats(r)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.ink)
                Text("Chain: \(r.lastVerify ?? "never verified")").font(.system(size: 11))
                    .foregroundStyle(r.lastVerify?.hasPrefix("BROKEN") == true ? Theme.red : Theme.mute)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        act(r, "Open document") { manager.openDocument(r) }
                        act(r, "Reveal document") { manager.revealDocument(r) }
                        act(r, "Reveal proof folder") { manager.revealProofFolder(r) }
                    }
                    HStack(spacing: 6) {
                        act(r, "Verify chain") { manager.verify(r) }
                        act(r, "Export proof") { manager.export(r, includePhotos: includePhotos) }
                        if r.status == .ended { act(r, "Resume watching") { manager.resume(r) } }
                    }
                }
                .buttonStyle(PillButton())
                .padding(.top, 2)
                if let note = notes[r.id] {
                    Text(note).font(.system(size: 11))
                        .foregroundStyle(["OK", "Watching", "Exported"].contains { note.hasPrefix($0) } ? Theme.blue : Theme.red)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    private func stats(_ r: ProofRecord) -> String {
        let keys = r.keys.map { "\($0.formatted()) keys" } ?? "keys off"
        let flags = r.flags == 1 ? "1 flag" : "\(r.flags) flags"
        return "\(r.words.formatted()) words · \(keys) · \(flags) · \(Self.date.string(from: r.created))"
    }

    private func act(_ r: ProofRecord, _ title: String, _ run: @escaping () -> String?) -> some View {
        Button(title) { notes[r.id] = run() }
    }
}
