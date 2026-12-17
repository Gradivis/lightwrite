import Foundation

/// How bright the menu-bar ring is, 0 to 1: dim while nothing is watched, and while evidence is being recorded it
/// rises softly with the keys pressed this session (steady when key counting is off).
public enum WriteRingGlow {
    public static let idle = 0.2
    public static let watchingWithoutKeys = 0.55

    public static func brightness(watching: Int, keys: Int, keysOn: Bool) -> Double {
        guard watching > 0 else { return idle }
        guard keysOn else { return watchingWithoutKeys }
        return 0.4 + 0.55 * (1 - exp(-Double(max(keys, 0)) / 1500))
    }

    /// The scanline flicker while writing: a brief blink every few seconds, never a steady strobe.
    public static func flickers(at time: TimeInterval) -> Bool {
        time.truncatingRemainder(dividingBy: 3.4) < 0.12
    }
}
