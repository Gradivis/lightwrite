import AppKit
import AVFoundation
import ServiceManagement

/// Owns every watch: one timer polls Pages each interval, starts watches for newly opened saved documents
/// (auto-watch), and closes a watch with its SUMMARY when the document closes or Pages quits.
@MainActor
final class WatchManager: ObservableObject {
    static let shared = WatchManager()

    struct Watch: Identifiable {
        let doc: Pages.Doc
        let watcher: Watcher
        let folder: URL
        var keysAtLastPoll: Int
        /// The proof record's totals from earlier sessions of this log.
        let baseKeys: Int?
        let baseFlags: Int
        var id: String { doc.key }
        var proofID: String { folder.path }
    }

    @Published private(set) var watches: [Watch] = []
    @Published private(set) var proofs: [ProofRecord] = []
    @Published private(set) var keysOn = false
    @Published private(set) var automationDenied = false
    @Published private(set) var pagesRunning = Pages.isRunning
    @Published var message: String?

    @Published var autoWatch: Bool { didSet { defaults.set(autoWatch, forKey: "autoWatch") } }
    @Published var interval: Int { didSet { settingsChanged("interval") } }
    @Published var jump: Int { didSet { settingsChanged("jump") } }
    @Published var cameraOn: Bool { didSet { cameraSwitched() } }
    /// The chosen camera's uniqueID; nil means the built-in one.
    @Published var cameraID: String? { didSet { defaults.set(cameraID, forKey: "cameraID") } }
    @Published private(set) var cameraDenied = false

    private let defaults = UserDefaults.standard
    private let keys = KeyCounter()
    private var timer: Timer?
    private var scheduler = PollScheduler()
    private var nudge: Timer?
    private var quitDone: (@MainActor @Sendable () -> Void)?
    private var userStopped: Set<String> = []
    private var pendingRestart: Task<Void, Never>?
    /// Document paths opened by "Resume watching": watched when Pages lists them, even with auto-watch off.
    private var pendingResume: Set<String> = []
    private let index = ProofIndex()
    private var photos = PhotoSchedule()
    private var lastKeyAt: TimeInterval?
    private var capturing = false

    private init() {
        defaults.register(defaults: ["autoWatch": true, "interval": 20, "jump": 40, "cameraPhotos": false])
        autoWatch = defaults.bool(forKey: "autoWatch")
        interval = defaults.integer(forKey: "interval")
        jump = defaults.integer(forKey: "jump")
        cameraOn = defaults.bool(forKey: "cameraPhotos")
        cameraID = defaults.string(forKey: "cameraID")
        proofs = index.records
        cameraDenied = cameraOn && AVCaptureDevice.authorizationStatus(for: .video) != .authorized
            && AVCaptureDevice.authorizationStatus(for: .video) != .notDetermined
    }

    func launch() {
        if !KeyCounter.hasAccess { CGRequestListenEventAccess() }
        keys.onKey = { command in MainActor.assumeIsolated { WatchManager.shared.keyPressed(command: command) } }
        keysOn = keys.start()
        if !defaults.bool(forKey: "loginItemSet") {
            defaults.set(true, forKey: "loginItemSet")
            try? SMAppService.mainApp.register()
        }
        // Leaving Pages or quitting it is when a document may be about to close: read it while it still can be.
        for name in [NSWorkspace.didDeactivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard Pages.isPages(app?.bundleIdentifier) else { return }
                MainActor.assumeIsolated { self.requestPoll() }
            }
        }
        restartTimer()
        tick()
    }

    // MARK: Menu actions

    func watchFrontDocument() {
        guard Pages.isRunning else { message = "Pages is not running."; return }
        Pages.queue.async {
            let list = Pages.documents()
            DispatchQueue.main.async {
                switch list {
                case .docs(let docs) where !docs.isEmpty:
                    let doc = docs[0]
                    self.userStopped.remove(doc.key)
                    if self.watches.contains(where: { $0.id == doc.key }) {
                        self.message = "Already watching \(doc.name)."
                    } else {
                        self.start(doc)
                        self.message = doc.path.isEmpty ? "\(doc.name) is not saved yet: watching it by name, with no pointer file." : nil
                    }
                case .docs: self.message = "Pages has no document open."
                case .notRunning: self.message = "Pages is not running."
                case .failed(let code): self.noteFailure(code)
                }
            }
        }
    }

    func stop(_ watch: Watch) {
        userStopped.insert(watch.id)
        end(watch.id, reason: "stopped by user")
    }

    func stopAll(reason: String) {
        for w in watches {
            w.watcher.summary(reason: reason)
            index.end(w.proofID)
        }
        watches = []
        saveIndex()
    }

    // MARK: New writing

    /// Opens Pages if needed, makes a blank document saved as `<folder>/<title>.pages` (never over an existing
    /// file or log), brings Pages forward and starts watching it. Returns nil on success, else a plain message.
    func startWriting(title: String, folder: URL, progress: @escaping (String) -> Void) async -> String? {
        let wanted = Storage.safeName(title)
        let name = NewWriting.uniqueTitle(wanted) { t in
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(t + ".pages").path)
                || FileManager.default.fileExists(atPath: Storage.folder(root: Storage.defaultRoot, title: t).folder.path)
        }
        let path = folder.appendingPathComponent(name + ".pages").path
        if !Pages.isRunning {
            progress("Opening Pages...")
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Pages.bundleID) else {
                return "Pages is not installed."
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config) } catch {
                return "Pages could not be opened: \(error.localizedDescription)"
            }
        }
        progress("Waiting for Pages to finish loading...")
        switch await onPagesQueue({ Pages.waitUntilReady(timeout: 30) }) {
        case .ready: break
        case .denied:
            automationDenied = true
            return "LightWrite is not allowed to control Pages. Allow it under Privacy & Security > Automation, then try again."
        case .timedOut:
            return "Pages did not answer within 30 seconds. Try again once Pages has finished opening."
        }
        progress("Creating \(name).pages...")
        switch await onPagesQueue({ Pages.createDocument(at: path) }) {
        case .failure(let e) where e.code == -1:
            return "Pages made a new document but did not save it in \(ProofRecord.shortPath(folder.path)). It is still open in Pages, unsaved."
        case .failure(let e) where e.code == Pages.notAuthorised:
            automationDenied = true
            return "LightWrite is not allowed to control Pages. Allow it under Privacy & Security > Automation, then try again."
        case .failure(let e):
            return "Pages could not create the document (error \(e.code))."
        case .success(let doc):
            NSRunningApplication.runningApplications(withBundleIdentifier: Pages.bundleID).first?.activate()
            userStopped.remove(doc.key)
            if !watches.contains(where: { $0.id == doc.key }) { start(doc) }
            return nil
        }
    }

    private func onPagesQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in Pages.queue.async { cont.resume(returning: work()) } }
    }

    // MARK: Proof library actions (each returns a plain message, or nil when there is nothing to say)

    private func documentURL(_ record: ProofRecord) -> (URL?, String?) {
        guard !record.documentPath.isEmpty else { return (nil, "This writing was never saved, so it has no document path.") }
        let url = URL(fileURLWithPath: record.documentPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (nil, "Document not found at the saved path: \(ProofRecord.shortPath(url.path)).")
        }
        return (url, nil)
    }

    func openDocument(_ record: ProofRecord) -> String? {
        let (url, error) = documentURL(record)
        guard let url else { return error }
        guard let pages = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Pages.bundleID) else { return "Pages is not installed." }
        NSWorkspace.shared.open([url], withApplicationAt: pages, configuration: NSWorkspace.OpenConfiguration())
        return nil
    }

    func revealDocument(_ record: ProofRecord) -> String? {
        let (url, error) = documentURL(record)
        guard let url else { return error }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return nil
    }

    func revealProofFolder(_ record: ProofRecord) -> String? {
        guard FileManager.default.fileExists(atPath: record.proofFolder) else {
            return "Proof folder not found at \(ProofRecord.shortPath(record.proofFolder))."
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.proofFolder)])
        return nil
    }

    func verify(_ record: ProofRecord) -> String {
        guard let text = try? String(contentsOf: record.logURL, encoding: .utf8) else {
            return "Could not read the log at \(ProofRecord.shortPath(record.logURL.path))."
        }
        let bad = Chain.verify(text: text)
        let photos = PhotoCheck.check(logText: text, folder: URL(fileURLWithPath: record.proofFolder))
        index.setVerify(record.id, ProofRecord.verifyText(bad, photos: photos))
        saveIndex()
        let photoLine = photos.summary.map { "\n\($0)" } ?? ""
        guard let bad else { return (photos.ok ? "OK: the hash chain is intact." : "The hash chain is intact.") + photoLine }
        return "Broken at line \(bad): \(text.components(separatedBy: "\n")[bad - 1])" + photoLine
    }

    /// Copies the proof folder into a folder the user picks, photos only when asked.
    func export(_ record: ProofRecord, includePhotos: Bool) -> String? {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export here"
        panel.message = includePhotos ? "Export the proof with its photos." : "Export the proof without photos (their hashes stay in the log)."
        guard panel.runModal() == .OK, let dest = panel.url else { return nil }
        do {
            let out = try ProofExport.export(proofFolder: URL(fileURLWithPath: record.proofFolder), to: dest,
                                             includePhotos: includePhotos)
            NSWorkspace.shared.activateFileViewerSelecting([out])
            return "Exported to \(ProofRecord.shortPath(out.path))."
        } catch {
            return "Export failed: \(error.localizedDescription)"
        }
    }

    /// Opens the document in Pages; it is watched on the next poll that finds it open.
    func resume(_ record: ProofRecord) -> String? {
        let (_, error) = documentURL(record)
        if let error { return error }
        pendingResume.insert(record.documentPath)
        userStopped.remove(record.documentPath)
        if let error = openDocument(record) { return error }
        tick()
        return "Watching starts as soon as Pages has the document open."
    }

    private func saveIndex() {
        index.save()
        proofs = index.records
    }

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                message = "Could not change Open at login: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Polling

    private func restartTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: TimeInterval(interval), repeats: true) { _ in
            MainActor.assumeIsolated { WatchManager.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func keyPressed(command: Bool) {
        guard !watches.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        scheduler.key(at: now, command: command)
        schedule()
        lastKeyAt = now
        photoCheck(now: now)
    }

    // MARK: Camera evidence photos

    /// Runs on each key while watching: arms the first random gap, and takes the photo once it is due.
    private func photoCheck(now: TimeInterval) {
        guard cameraOn, !capturing else { return }
        guard photos.dueAt != nil else {
            var rng = SystemRandomNumberGenerator()
            photos.arm(now: now, gap: PhotoSchedule.gap(using: &rng))
            return
        }
        let typing = PhotoSchedule.typing(watching: watches.count, keysOn: keysOn, lastKey: lastKeyAt, now: now)
        guard photos.shouldCapture(now: now, typing: typing) else { return }
        capturing = true
        camera().capture { result in
            MainActor.assumeIsolated { WatchManager.shared.photoTaken(result) }
        }
    }

    /// Every watched log gets the photo (or the reason there is none), with its own key count at that moment.
    private func photoTaken(_ result: CaptureResult) {
        capturing = false
        if case .skipped(let reason, _) = result, reason == "camera access denied" { cameraDenied = true }
        for w in watches {
            let keys = w.watcher.keysOn ? w.watcher.stats.keys + max(0, self.keys.total - w.keysAtLastPoll) : nil
            w.watcher.photo(result, keys: keys)
        }
        var rng = SystemRandomNumberGenerator()
        photos.arm(now: ProcessInfo.processInfo.systemUptime, gap: PhotoSchedule.gap(using: &rng))
    }

    private func camera() -> Camera {
        let id = cameraID ?? Camera.defaultID
        return Camera(deviceID: id, savedName: cameraID == nil ? nil : defaults.string(forKey: "cameraName"))
    }

    func chooseCamera(_ choice: Camera.Choice?) {
        defaults.set(choice?.name, forKey: "cameraName")
        cameraID = choice?.id
    }

    private func cameraSwitched() {
        defaults.set(cameraOn, forKey: "cameraPhotos")
        photos.disarm()
        guard cameraOn else { cameraDenied = false; return }
        Camera.requestAccess { ok in MainActor.assumeIsolated { WatchManager.shared.cameraDenied = !ok } }
    }

    /// A photo on demand, outside any log, saved as ~/LightWrite-Logs/camera-test.jpg and opened.
    func testPhoto() {
        guard !capturing else { return }
        capturing = true
        message = "Taking a test photo..."
        camera().capture { result in
            MainActor.assumeIsolated { WatchManager.shared.testPhotoTaken(result) }
        }
    }

    private func testPhotoTaken(_ result: CaptureResult) {
        capturing = false
        switch result {
        case .skipped(let reason, let camera):
            if reason == "camera access denied" { cameraDenied = true }
            message = "No test photo: \(reason) (\(camera))."
        case .jpeg(let data, let camera):
            let url = Storage.defaultRoot.appendingPathComponent("camera-test.jpg")
            try? FileManager.default.createDirectory(at: Storage.defaultRoot, withIntermediateDirectories: true)
            do {
                try data.write(to: url, options: .atomic)
                message = "Test photo from \(camera): \(data.count / 1024) KB, saved as ~/LightWrite-Logs/camera-test.jpg."
                NSWorkspace.shared.open(url)
            } catch {
                message = "The test photo could not be saved: \(error.localizedDescription)"
            }
        }
    }

    private func requestPoll() {
        scheduler.request()
        schedule()
    }

    /// Arms one short timer for the next read the scheduler wants, or reads now.
    private func schedule() {
        nudge?.invalidate()
        nudge = nil
        guard let delay = scheduler.delay(now: ProcessInfo.processInfo.systemUptime) else { return }
        if delay == 0 { tick(); return }
        let t = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated { WatchManager.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        nudge = t
    }

    /// Reads once more before LightWrite quits, then calls `done` (after at most 5 seconds, whatever Pages does).
    func pollBeforeQuit(_ done: @escaping @MainActor @Sendable () -> Void) {
        guard !watches.isEmpty else { DispatchQueue.main.async(execute: done); return }
        quitDone = done
        requestPoll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.finishQuit() }
    }

    private func finishQuit() {
        let done = quitDone
        quitDone = nil
        done?()
    }

    func tick() {
        if !keysOn, keys.start() {
            keysOn = true
            restartAll(reason: "key counting turned on")
        }
        pagesRunning = Pages.isRunning
        guard scheduler.begin() else { return }
        nudge?.invalidate()
        nudge = nil
        let names = watches.map(\.doc.name)
        // Taken before the read, so a key pressed during it counts towards the next read, never this one.
        let total = keys.total
        Pages.queue.async {
            let list = Pages.documents()
            var texts: [String: ReadResult] = [:]
            for name in names { texts[name] = Pages.text(of: name) }
            DispatchQueue.main.async {
                self.apply(list, texts, total: total)
                self.scheduler.finish()
                self.schedule()
                if !self.scheduler.running { self.finishQuit() }
            }
        }
    }

    private func keysSinceLastPoll(_ i: Int, total: Int) -> Int? {
        defer { watches[i].keysAtLastPoll = total }
        // max: a watch started while the read was in flight began from a later total.
        return watches[i].watcher.keysOn ? max(0, total - watches[i].keysAtLastPoll) : nil
    }

    private func apply(_ list: Pages.List, _ texts: [String: ReadResult], total: Int) {
        switch list {
        case .notRunning:
            automationDenied = false
            for i in watches.indices.reversed() {
                watches[i].watcher.poll(.gone, keys: keysSinceLastPoll(i, total: total))
                end(watches[i].id, reason: "document closed or Pages quit")
            }
            userStopped = []
            return
        case .failed(let code):
            automationDenied = code == Pages.notAuthorised
        case .docs:
            automationDenied = false
        }

        for i in watches.indices.reversed() {
            // A watch started while this poll was in flight gets its first reading next interval.
            guard let result = texts[watches[i].doc.name] else { continue }
            let keyCount = keysSinceLastPoll(i, total: total)
            let w = watches[i]
            if !w.watcher.poll(result, keys: keyCount) {
                end(w.id, reason: "document closed or Pages quit")
                continue
            }
            index.update(w.proofID, words: w.watcher.stats.polls > 0 ? w.watcher.words : nil,
                         keys: ProofRecord.total(base: w.baseKeys, session: w.watcher.keysOn ? w.watcher.stats.keys : nil),
                         flags: w.baseFlags + w.watcher.stats.flags)
        }
        if !texts.isEmpty { saveIndex() }

        guard case .docs(let docs) = list else { return }
        userStopped.formIntersection(docs.map(\.key))
        for doc in docs where !doc.path.isEmpty && !userStopped.contains(doc.key)
            && (autoWatch || pendingResume.contains(doc.key)) && !watches.contains(where: { $0.id == doc.key }) {
            pendingResume.remove(doc.key)
            start(doc)
        }
    }

    private func start(_ doc: Pages.Doc) {
        let title = Storage.title(name: doc.name, path: doc.path)
        let paths = Storage.folder(root: Storage.defaultRoot, title: title)
        try? FileManager.default.createDirectory(at: paths.folder, withIntermediateDirectories: true)
        let watcher = Watcher(logURL: paths.log, historyURL: paths.history, interval: interval, jump: jump,
                              docName: doc.name, docFile: doc.path.isEmpty ? "unsaved" : doc.path,
                              keysLabel: keysOn ? "pages-only" : nil)
        if !doc.path.isEmpty, let error = Storage.writePointer(docFile: doc.path, title: title, folder: paths.folder) {
            watcher.note("pointer file not written beside document: \(error)")
        }
        let record = index.begin(title: title, documentPath: doc.path, folder: paths.folder)
        watches.append(Watch(doc: doc, watcher: watcher, folder: paths.folder, keysAtLastPoll: keys.total,
                             baseKeys: record.keys, baseFlags: record.flags))
        saveIndex()
    }

    private func end(_ id: String, reason: String) {
        guard let i = watches.firstIndex(where: { $0.id == id }) else { return }
        watches[i].watcher.summary(reason: reason)
        index.end(watches[i].proofID)
        watches.remove(at: i)
        if watches.isEmpty { photos.disarm() }
        saveIndex()
    }

    /// Closes each watch's session and opens a new one on the same log, so every session has one interval,
    /// one paste threshold and one key-counting rule from START to SUMMARY.
    private func restartAll(reason: String) {
        let docs = watches.map(\.doc)
        stopAll(reason: reason)
        docs.forEach(start)
    }

    /// Stepper clicks arrive one by one: wait for them to settle, then restart once.
    private func settingsChanged(_ key: String) {
        defaults.set(key == "interval" ? interval : jump, forKey: key)
        pendingRestart?.cancel()
        pendingRestart = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            restartTimer()
            if !watches.isEmpty { restartAll(reason: "settings changed") }
        }
    }

    private func noteFailure(_ code: Int) {
        automationDenied = code == Pages.notAuthorised
        message = automationDenied ? nil : "Pages did not answer (error \(code))."
    }
}
