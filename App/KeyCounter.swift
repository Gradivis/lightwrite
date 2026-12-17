import AppKit
import CoreGraphics

/// Counts key-downs while Pages is the frontmost app, through an in-process, listen-only event tap.
///
/// Privacy rule: this records the NUMBER of key presses only. The one other thing it looks at is whether the
/// Command modifier was held (so Cmd-S, Cmd-W, Cmd-Q or Cmd-V can trigger an immediate read); the Command modifier
/// is noted, never which key. It never reads the key code or the characters, and stores nothing but a running
/// integer. Listen-only means it cannot change or block input.
final class KeyCounter {
    private(set) var total = 0
    /// Called on the main thread after each counted key; the argument is whether Command was held.
    var onKey: ((Bool) -> Void)?
    private var tap: CFMachPort?

    var isOn: Bool { tap != nil }

    static var hasAccess: Bool { CGPreflightListenEventAccess() }

    /// Starts the tap if Input Monitoring allows it. Cheap to call again; returns whether counting is on.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        guard Self.hasAccess else { return false }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let counter = Unmanaged<KeyCounter>.fromOpaque(info).takeUnretainedValue()
            if type == .keyDown {
                if Pages.isPages(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
                    counter.total += 1
                    counter.onKey?(event.flags.contains(.maskCommand))
                }
            } else if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, let tap = counter.tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                          callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        // The main run loop: the callback and every reader of `total` stay on the main thread.
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        return true
    }
}
