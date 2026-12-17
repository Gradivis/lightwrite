import AppKit

/// Reads Pages through in-process NSAppleScript, so the Automation grant belongs to LightWrite itself.
/// Every call checks that Pages is running first and never launches it. Call only from `Pages.queue`.
enum Pages {
    /// Resolved on each use, so starting the other Pages (Creator Studio or the old iWork one) is picked up at once.
    static var bundleID: String {
        let running = Set(PagesApp.ids.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty })
        let installed = Set(PagesApp.ids.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
        return PagesApp.resolve(running: running, installed: installed) ?? PagesApp.creatorStudio
    }

    static func isPages(_ id: String?) -> Bool { id.map(PagesApp.ids.contains) ?? false }

    static let queue = DispatchQueue(label: "com.dinidh.lightwrite.pages")
    static let notAuthorised = -1743

    struct Doc: Hashable {
        let name: String
        /// Empty for a document that has never been saved.
        let path: String
        var key: String { path.isEmpty ? "unsaved:" + name : path }
    }

    enum List {
        case docs([Doc])
        case notRunning
        case failed(code: Int)
    }

    private static let gone = "__LIGHTWRITE_GONE__"

    static var isRunning: Bool { PagesApp.ids.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } }

    /// Open documents, front first.
    static func documents() -> List {
        guard isRunning else { return .notRunning }
        let body = """
        set out to ""
        repeat with d in documents
            set p to ""
            try
                set p to POSIX path of (file of d as alias)
            end try
            set out to out & (name of d) & tab & p & linefeed
        end repeat
        return out
        """
        switch run(guarded(body)) {
        case .failure(let code): return .failed(code: code)
        case .success(let out) where out == gone: return .notRunning
        case .success(let out):
            return .docs(out.split(separator: "\n").map { line in
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                var path = parts.count > 1 ? String(parts[1]) : ""
                while path.hasSuffix("/") { path.removeLast() }
                return Doc(name: String(parts[0]), path: path)
            })
        }
    }

    static func text(of name: String) -> ReadResult {
        guard isRunning else { return .gone }
        let q = quote(name)
        switch run(guarded("if not (exists document \(q)) then return \"\(gone)\"\nreturn body text of document \(q)")) {
        case .failure: return .failed
        case .success(let out): return out == gone ? .gone : .text(out)
        }
    }

    enum Ready { case ready, denied, timedOut }

    /// Polls until Pages answers AppleScript (it does with the template chooser up), or `timeout` passes.
    static func waitUntilReady(timeout: TimeInterval) -> Ready {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch run(guarded("return count of documents")) {
            case .success(let out) where out != gone: return .ready
            case .failure(let code) where code == notAuthorised: return .denied
            default: Thread.sleep(forTimeInterval: 0.5)
            }
        }
        return .timedOut
    }

    /// Makes a blank document and saves it at `path`. Runs once, never retried: a retry could make a second document.
    static func createDocument(at path: String) -> Result<Doc, PagesError> {
        let body = """
        try
            set d to make new document with properties {document template:template "Blank"}
        on error
            set d to make new document
        end try
        save d in (POSIX file \(quote(path)))
        set p to ""
        try
            set p to POSIX path of (file of d as alias)
        end try
        return (name of d) & tab & p
        """
        switch run(guarded(body), attempts: 1) {
        case .failure(let code): return .failure(PagesError(code: code))
        case .success(let out) where out == gone: return .failure(PagesError(code: 0))
        case .success(let out):
            let parts = out.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            var saved = parts.count > 1 ? String(parts[1]) : ""
            while saved.hasSuffix("/") { saved.removeLast() }
            guard !saved.isEmpty else { return .failure(PagesError(code: -1)) }
            return .success(Doc(name: String(parts[0]), path: saved))
        }
    }

    struct PagesError: Error { let code: Int }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func guarded(_ body: String) -> String {
        let app = "application id \(quote(bundleID))"
        return """
        if \(app) is not running then return "\(gone)"
        with timeout of 15 seconds
        tell \(app)
        \(body)
        end tell
        end timeout
        """
    }

    private enum Outcome { case success(String), failure(Int) }

    /// Runs the script, retrying once by default. The failure carries the AppleScript error number (-1743: not allowed).
    private static func run(_ source: String, attempts: Int = 2) -> Outcome {
        var code = 0
        for _ in 0..<attempts {
            var error: NSDictionary?
            if let result = NSAppleScript(source: source)?.executeAndReturnError(&error) {
                return .success(result.stringValue ?? "")
            }
            code = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == notAuthorised { break }
        }
        return .failure(code)
    }
}
