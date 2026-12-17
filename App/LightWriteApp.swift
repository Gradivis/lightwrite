import AppKit
import SwiftUI

/// Menu-bar only (LSUIElement): watches Apple Pages documents and keeps a hash-chained drafting log for each.
@main
struct LightWriteApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @ObservedObject private var manager = WatchManager.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
        } label: {
            Image(systemName: manager.watches.isEmpty ? "pencil" : "pencil.circle.fill")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opening LightWrite by hand shows New writing; the login launch stays quietly in the menu bar.
    private var loginItem = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        loginItem = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
            || ProcessInfo.processInfo.systemUptime < 120
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            WatchManager.shared.launch()
            if !loginItem { Windows.newWriting() }
        }
    }

    /// Opening it again while it runs (Finder, Spotlight, Launchpad) also shows New writing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { Windows.newWriting() }
        return false
    }

    /// One last read of each watched document before quitting, so the last few seconds of writing are logged.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            WatchManager.shared.pollBeforeQuit { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    /// Quitting, logging out or shutting down closes every open log with its SUMMARY.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { WatchManager.shared.stopAll(reason: "LightWrite quit") }
    }
}
