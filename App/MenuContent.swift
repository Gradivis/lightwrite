import AppKit
import SwiftUI

/// The menu-bar popover: the ring round a New writing button, one status block per watched document, then the
/// actions, settings (folded away) and Quit.
struct MenuContent: View {
    @ObservedObject private var manager = WatchManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    @State private var cameras: [Camera.Choice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("LIGHTWRITE").font(.system(size: 11, weight: .semibold)).tracking(1.4).foregroundStyle(Theme.ink)
                    .glitchSplit()
                Spacer()
                Text("Pages drafting log").font(.system(size: 12)).foregroundStyle(Theme.ink)
            }
            if !manager.keysOn { inputMonitoringNeeded }
            if manager.automationDenied { automationNeeded }
            if manager.cameraOn && manager.cameraDenied { cameraNeeded }
            ring.frame(maxWidth: .infinity).padding(.vertical, 6)
            watchList
            if let message = manager.message {
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("New writing...") { Windows.newWriting() }.buttonStyle(PillButton(size: 11, dim: Theme.ink))
                Button("Writing proofs...") { Windows.proofs() }.buttonStyle(PillButton(size: 11, dim: Theme.ink))
                Spacer()
                moreMenu
            }
            if showSettings {
                Rectangle().fill(Theme.line).frame(height: 1)
                options
            }
            HStack {
                pill("SETTINGS", lit: showSettings) { showSettings.toggle() }
                Spacer()
                pill("QUIT") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 368)
        .darkGlassPanel()
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        // Checkboxes and steppers otherwise take the system accent, which is often blue.
        .tint(Theme.red)
        .onAppear { manager.message = nil }
    }

    /// Reads the watchers once a second (they are not observable), like the watch list below.
    private var ring: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let keys = manager.watches.reduce(0) { $0 + ($1.watcher.keysOn ? $1.watcher.stats.keys : 0) }
            let glow = WriteRingGlow.brightness(watching: manager.watches.count, keys: keys, keysOn: manager.keysOn)
            WriteRing(brightness: glow, active: !manager.watches.isEmpty, size: 240, hub: 152) {
                Button { Windows.newWriting() } label: {
                    VStack(spacing: 5) {
                        NeonIcon(name: "doc.text", size: 32)
                        Text("NEW WRITING").font(.system(size: 12, weight: .bold, design: .monospaced)).tracking(1.2)
                            .foregroundStyle(Theme.ink).glitchSplit()
                        Text(manager.watches.isEmpty ? "NOT WATCHING" : manager.keysOn ? "\(keys) KEYS" : "WATCHING")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.1).foregroundStyle(Theme.ink)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("New writing: a blank Pages document, saved and watched from the first key")
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.2), value: glow)
        }
    }

    /// The less used actions, kept out of the way.
    private var moreMenu: some View {
        Menu {
            Button("Watch front Pages document") { manager.watchFrontDocument() }
            Button("Reveal logs in Finder", action: revealLogs)
            Button("Verify a log...", action: verifyLog)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .light)).foregroundStyle(Theme.ink)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.75))
        .help("Watch front document, reveal logs, verify a log")
    }

    private var watchList: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 8) {
                if manager.watches.isEmpty {
                    Text(manager.pagesRunning ? "Not watching anything yet. Open a saved document in Pages."
                                              : "Pages is not running.")
                        .font(.system(size: 13)).foregroundStyle(Theme.ink)
                }
                ForEach(manager.watches) { watch in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(watch.doc.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(details(watch)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.ink)
                        Text(watch.watcher.lastFlag.map { "Last flag: \($0)" } ?? "No flags")
                            .font(.system(size: 12)).foregroundStyle(watch.watcher.lastFlag == nil ? Theme.ink : Theme.red)
                        action("Stop watching") { manager.stop(watch) }.help("Stop watching \(watch.doc.name)")
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.glassPanel, in: RoundedRectangle(cornerRadius: Theme.corner))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(Theme.line))
                }
            }
        }
    }

    private func details(_ watch: WatchManager.Watch) -> String {
        let w = watch.watcher
        let keys = w.keysOn ? "\(w.stats.keys) keys" : "keys off"
        let s = w.elapsed
        return "\(w.words) words · \(keys) · \(String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))"
    }

    private var inputMonitoringNeeded: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Input Monitoring needed").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.red)
            Text("Watching carries on without key counts (logged as keys=off). Turn LightWrite on, then quit and reopen it.")
                .font(.system(size: 12)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            action("Open Input Monitoring settings") {
                NSApp.activate()
                CGRequestListenEventAccess()
                openSettings("Privacy_ListenEvent")
            }
        }
    }

    private var automationNeeded: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pages access needed").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.red)
            Text("Allow LightWrite to control Pages under Automation, so it can read the document text.")
                .font(.system(size: 12)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            action("Open Automation settings") { openSettings("Privacy_Automation") }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Auto-watch every Pages document I open", isOn: $manager.autoWatch)
            Toggle("Open at login", isOn: Binding(get: { manager.openAtLogin }, set: { manager.openAtLogin = $0 }))
            Stepper("Check every \(manager.interval) s", value: $manager.interval, in: 5...300, step: 5)
            Stepper("Paste flag from \(manager.jump) words", value: $manager.jump, in: 10...500, step: 10)
            Toggle("Camera evidence photos", isOn: $manager.cameraOn)
                .help("While you type, a small photo every 5 to 15 minutes; its hash goes into the log")
            if manager.cameraOn {
                Picker("Camera", selection: Binding(get: { manager.cameraID ?? "" }, set: { id in
                    manager.chooseCamera(cameras.first { $0.id == id })
                })) {
                    Text("Built-in camera").tag("")
                    ForEach(cameras.filter { $0.id != Camera.defaultID }) { Text($0.name).tag($0.id) }
                    if let id = manager.cameraID, !cameras.contains(where: { $0.id == id }) {
                        Text("\(UserDefaults.standard.string(forKey: "cameraName") ?? "Chosen camera") (not connected)").tag(id)
                    }
                }
                .pickerStyle(.menu)
                .onAppear { cameras = Camera.available() }
                action("Take a test photo") { manager.testPhoto() }
                    .help("One photo now, saved as ~/LightWrite-Logs/camera-test.jpg (not in any log)")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.ink)
        .toggleStyle(.checkbox)
    }

    private var cameraNeeded: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Camera access needed").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.red)
            Text("Camera evidence photos are on, but LightWrite may not use the camera, so each one is logged as skipped.")
                .font(.system(size: 12)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            action("Open Camera settings") { openSettings("Privacy_Camera") }
        }
    }

    private func action(_ title: String, run: @escaping () -> Void) -> some View {
        Button(title, action: run).buttonStyle(PillButton(size: 11, dim: Theme.ink))
    }

    private func pill(_ title: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PillButton(lit: lit, size: 11, dim: Theme.ink))
    }

    private func openSettings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func revealLogs() {
        try? FileManager.default.createDirectory(at: Storage.defaultRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Storage.defaultRoot)
    }

    private func verifyLog() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.directoryURL = Storage.defaultRoot
        panel.allowedContentTypes = [.plainText]
        panel.message = "Choose a LightWrite or PagesWatch log to check its hash chain."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            alert.messageText = "Could not read \(url.lastPathComponent)."
            alert.runModal()
            return
        }
        let photos = PhotoCheck.check(logText: text, folder: url.deletingLastPathComponent())
        let photoLine = photos.summary.map { "\n\n\($0)" } ?? ""
        if let bad = Chain.verify(text: text) {
            alert.alertStyle = .warning
            alert.messageText = "Broken: the first bad line is line \(bad)."
            alert.informativeText = text.components(separatedBy: "\n")[bad - 1] + photoLine
        } else if !photos.ok && !photos.notIncluded {
            alert.alertStyle = .warning
            alert.messageText = "The hash chain is intact, but photos do not match."
            alert.informativeText = url.path + photoLine
        } else {
            alert.messageText = "OK: the hash chain is intact."
            alert.informativeText = url.path + photoLine
        }
        alert.runModal()
    }
}

extension View {
    /// Dark glass whatever is behind the panel: preferredColorScheme does not reach the MenuBarExtra window's own
    /// material, which turns light grey over a light window and washes the text out. So the window is set to darkAqua
    /// and a black tint sits under the content; the glass stays see-through, as in LightPod.
    func darkGlassPanel() -> some View {
        background(Color.black.opacity(0.35)).background(DarkAquaWindow())
    }
}

private struct DarkAquaWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
