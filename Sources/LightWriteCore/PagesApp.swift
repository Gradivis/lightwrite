/// Which Pages to talk to. The Creator Studio Pages (com.apple.Pages, 16.0+) replaced the old iWork Pages
/// (com.apple.iWork.Pages); both can be installed side by side and share the same AppleScript dictionary.
public enum PagesApp {
    public static let creatorStudio = "com.apple.Pages"
    public static let iWork = "com.apple.iWork.Pages"
    /// Newest first: the order of preference.
    public static let ids = [creatorStudio, iWork]

    /// A running Pages wins (newest first), else the newest installed one, else nil.
    public static func resolve(running: Set<String>, installed: Set<String>) -> String? {
        ids.first(where: running.contains) ?? ids.first(where: installed.contains)
    }
}
