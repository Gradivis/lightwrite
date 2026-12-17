# LightWrite

Free and MIT licensed. If it is useful, you can tip for developing it: https://ko-fi.com/dinidh

A menu-bar app that records process evidence while a document is written in Apple Pages: how the text grew over time, how many keys were pressed, and when large blocks appeared at once. Each log is hash-chained so later edits to it can be detected. Part of the Light family (LightTable, LightPod, LightSwitch).

It replaces `pageswatch` (a Python script with a Swift helper and an AppleScript launcher). That chain of separate processes never held its macOS permissions reliably, so the key count always read 0. LightWrite does everything inside one signed app process, so Input Monitoring and Automation belong to LightWrite itself. The log format is unchanged: old PagesWatch logs verify in LightWrite, and LightWrite logs verify with `pageswatch --verify`.

![New writing window](docs/new-writing.png)

![Writing proofs window](docs/writing-proofs.png)

What a log looks like, with a made-up example and a walkthrough of each flag: [docs/sample-log.md](docs/sample-log.md).

## Using it

### Starting a new writing

Open LightWrite (or click **NEW WRITING** in the centre of the menu-bar ring, or choose **New writing...** below it). A small window asks for a Title (default `Writing YYYY-MM-DD`) and a Folder (asked every time, starting at the last one used; the first default is ~/Documents). **Start writing** opens Pages if it is not running, waits up to 30 seconds for it to answer, makes a blank document, saves it as `<folder>/<title>.pages`, brings Pages forward and starts watching at once, so key counting and the log begin from the first key. An existing document is never overwritten: if `<title>.pages` (or a proof folder of that name) already exists, the name gets " 2", " 3" and so on. The window then closes and LightWrite stays in the menu bar. Opening the app at login does not show the window; opening it by hand, or again while it runs, does.

### Writing proofs

**Writing proofs...** in the menu lists every writing, newest first: title, where the document is, a status chip (blue while watching, grey when ended), words, keys, flags and date. Each row can open the document in Pages, reveal the document or its proof folder, verify the log's hash chain (the result is kept on the row) and, once ended, resume watching (it opens the document and watches it as soon as Pages has it open, even with auto-watch off). If a document has been moved or renamed since, the row says "Document not found at the saved path" instead.

The library is `~/LightWrite-Logs/index.json` (local, never iCloud): one record per proof folder with the document path, proof folder, created and ended dates, status, latest words, total keys and flags over every session, and the last verify result. It is updated at every poll and when a watch ends. Any log folder it does not know yet (on first launch, every existing one) is added by reading that log's own START, poll and SUMMARY lines; the index never reads the document text. Documents watched by auto-watch get records too.

### Watching

LightWrite starts at login and sits in the menu bar (a pencil; filled while it is watching). With **Auto-watch every Pages document I open** on (the default), every saved document you open in Pages is watched without a click. The watch ends, and the log gets its summary, when the document is closed, when Pages quits, or when LightWrite quits.

The menu shows, for each watched document: name, words, keys this session, elapsed time and the last flag. It also has:

- **Watch front Pages document**: watch the frontmost document now, including one that has never been saved (by name only, with no pointer file).
- **Stop watching <document>**: ends that watch with a summary. Auto-watch leaves it alone until it is closed and opened again.
- **Reveal logs in Finder** and **Verify a log...** (checks a log's hash chain and shows the first broken line).
- The check interval (default 20 seconds), the paste flag floor (default 40 words), and Open at login. Changing a setting closes each open session and starts a new one on the same log, so every session has one set of rules.

Besides the check interval, LightWrite reads a watched document soon after typing: 1.5 seconds after the last key, and at least every 5 seconds while typing goes on. It reads at once when a key is pressed with Command held in Pages (Cmd-S, Cmd-W, Cmd-Q, Cmd-V and the like), when you leave Pages, when Pages quits, and when LightWrite itself quits. Only one read runs at a time, each read adds one log line, and a snapshot is still kept only when the text changed. So the log has more lines while you type and none extra while you do not.

LightWrite launches Pages only when you choose Start writing. Otherwise it only reads Pages while Pages is running.

### Camera evidence photos (off by default)

With **Camera evidence photos** ticked in Settings, LightWrite takes a small photo (320 px wide JPEG, quality 0.5, about 10 to 20 KB) at random gaps of 5 to 15 minutes, only while a document is watched and you are typing in Pages (a key within the last minute). A photo that falls due during a pause is taken at the next key. The first time it is switched on, macOS asks for camera access; if it is refused, the menu says "Camera access needed" with a button to the Camera settings.

The **Camera** menu lists every camera macOS offers (built-in, USB, a Continuity Camera iPhone) and remembers the choice; the default is the built-in camera. If the chosen camera is not there (the lid is closed, it was unplugged) or does not answer within 6 seconds, no photo is taken and the log says why, so the gap is explained. The camera runs only for the moment of the photo, on its own queue, so typing and the Pages reads never wait for it. **Take a test photo** takes one now and opens it (`~/LightWrite-Logs/camera-test.jpg`, outside any log).

Each photo is saved in the proof folder's `photos/` and its SHA-256 goes into the log's hash chain (see Log format), so deleting or swapping a photo later shows up when the log is verified.

In **Writing proofs**, **Export proof** copies the proof folder (log, snapshots and, with **Include photos** ticked, the photos) into a folder you choose. The photo hashes are in the exported log either way. **Verify chain** and **Verify a log...** check the photos against their hashes too, and name any that are missing or changed; an export made without photos verifies as "photos not included".

## First run

1. Open `/Applications/LightWrite.app`. macOS asks for Input Monitoring: open System Settings, turn LightWrite on under Privacy & Security > Input Monitoring, then quit and reopen LightWrite. Until then the menu says "Input Monitoring needed" and watching carries on without key counts (`keys=off`).
2. Open a saved document in Pages (Pages Creator Studio, or the old Pages if that is the one running). macOS asks whether LightWrite may control Pages (Automation): allow it. If it was refused, the menu says "Pages access needed", with a button to the Automation settings.
3. macOS may ask once whether LightWrite may write in the folder that holds the document (for the pointer file). Allowing it is optional.

## Where things go

Everything that changes often stays local, outside iCloud: `~/LightWrite-Logs/<title>/`.

- `<title>-log.txt`: one line per poll, then a SUMMARY block (which includes the log folder).
- `<title>-history/`: a full-text snapshot each time the text changed, named `NNNN-YYYYMMDD-HHMMSS.txt`.
- `photos/`: camera evidence photos, when that is on, named `NNNN-YYYYMMDD-HHMMSS.jpg`.

The START line records the document's full path (inside the hash chain), and one small pointer file, `<title>-lightwrite.txt`, sits beside the document giving the log folder and document path. It is written only when it is missing or out of date, never on each poll; if it cannot be written, the log gets a NOTE line and watching carries on. Watching the same document again appends to the same log and continues the chain and snapshot numbering.

## Log format

```
2026-12-16T10:00:20+00:00 | words=412 | chars=2380 | delta=+9 | keys=61 | - | 3f9a1c0be27d4410
```

Timestamp, word count, character count, change in words since the last poll, key-downs in the interval, flags, hash. The START line records the document (`doc=` name, `path=` full path or `unsaved`) and the counting rule (`keys=pages-only` or `keys=off`). The hash is the first 16 hex characters of `sha256(previous hash + line without its hash)`, starting from sixteen zeros; every line, START, NOTE and SUMMARY included, is part of the chain.

Camera evidence photos add two kinds of line, both in the chain:

```
2026-12-17T10:12:40+00:00 | PHOTO | file=photos/0001-20261217-101240.jpg | sha256=<64 hex> | camera=FaceTime HD Camera | keys=812 | 9c0e...
2026-12-17T10:24:05+00:00 | PHOTO-SKIPPED | reason=no camera available | camera=iPhone Camera | keys=1460 | 51d7...
```

`keys` is the session's key count at that moment. Other reasons are `camera access denied` and `camera did not answer`.

Flags:

- `BASELINE`: the first reading of a session.
- `PASTE-SIZED JUMP`: words grew by more than `max(paste floor, keystrokes / 3)` in one interval. Ordinary typing needs about five or six keys per word, so more than one new word per three keys suggests text arrived without being typed.
- `TEXT-CHANGED-NO-KEYS`: the text changed with no keys pressed at all (only when key counting is on).
- `POLL-FAILED`: Pages did not answer within 15 seconds, twice.
- `FINAL-UNREAD`: the document closed (or Pages quit) after keys were pressed but before the text could be read again. The line carries those keys (`words=- | chars=- | delta=-`) so they are not lost; the text typed in that gap is not in the log or the snapshots. It is a gap in the record, not a sign of pasting, so it does not add to the flag count.

The summary's `active` is the number of interval-long stretches since START that had any keys, times the interval (reads now come more often than once per interval, so it no longer counts reads).

## Privacy rule (hard)

Key counting records **the number of key presses only**. The one other thing it looks at is whether the Command modifier was held, so that Cmd-S, Cmd-W, Cmd-Q or Cmd-V can trigger an immediate read: the Command modifier is noted, never which key. LightWrite never reads the key code, never reads characters, and stores nothing but a running integer (the Command flag is used at once and never stored). It uses a listen-only event tap, so it cannot change or block input. A key-down is counted only while Pages is the frontmost app.

## Limits

- Keys pressed in Pages but not into the document (menu shortcuts, a find box, a dialog) are still counted. With several documents watched at once, each one's count is every key typed in Pages in that interval.
- A paste followed by heavy typing within one interval can blur together. A shorter interval tightens this.
- Closing a document right after typing can still beat the last read: a Cmd-W or Cmd-Q read races Pages closing the document, and closing with the mouse (the red button, File > Close) gives no key to react to. What can be lost is at most the text typed since the previous read (about 1.5 to 5 seconds of typing); its keys are kept on a `FINAL-UNREAD` line.
- The text is Pages' body text, so headers, footers, text boxes and footnotes may not be included.
- A camera photo shows who was at the screen at that moment, not who typed every key in between.
- The hash chain shows whether the log was edited after the fact. It does not prove who typed, and someone with the file could rewrite the whole chain. For stronger evidence, send the final hash to someone (or email it to yourself) when you finish.

## Building

Needs Xcode (for `swiftc`, XCTest and `codesign`). Never build from an iCloud folder.

```
swift test --scratch-path ~/dev/scratch/lightwrite-spm   # the log, chain, flag and summary logic
scripts/build-app.sh                                     # builds and signs ~/dev/scratch/lightwrite-build/LightWrite.app
scripts/install-app.sh                                   # replaces /Applications/LightWrite.app (does not open it)
```

`build-app.sh` signs with the identity in `SIGN_IDENTITY`. Without it, the script uses the first line of `~/.config/lightwrite/sign-identity` if that file exists, else signs ad hoc with a warning. A stable identity is what lets the Input Monitoring and Automation grants survive rebuilds. Nothing may write into the bundle after signing, and icons are never set through Finder's Get Info: either breaks the seal, and with it the grants.

```
App/                     the menu-bar app (SwiftUI MenuBarExtra, NSAppleScript reader, event-tap key counter, camera,
                         New writing and Writing proofs windows)
Sources/LightWriteCore/  the log: hash chain, watcher, flags, summary, storage paths, proof index and log scan,
                         photo schedule, photo lines, photo check and export (no AppKit, unit tested)
Tests/                   XCTest, including a log written by pageswatch.py that must verify byte for byte
scripts/                 build-app.sh, install-app.sh
```

## Roadmap

| Item | State |
|---|---|
| Single-process app: auto-watch, key counting, hash-chained log, verify, pointer file | Built |
| New writing: open Pages, make and save a blank document, watch from the first key | Built |
| Writing proofs library (`index.json`) and window: open, reveal, verify, resume | Built |
| Prompt reads after typing, on Command chords, on leaving or quitting Pages and on quit; `FINAL-UNREAD` | Built |
| Pages Creator Studio (`com.apple.Pages`) with the old iWork Pages as fallback | Built |
| Camera evidence photos (random 5 to 15 min while typing, hashed into the chain), camera picker, proof export | Built |

## Decisions

- 2026-12-16: the look of the Writing proofs window is borrowed from LightPod, not shared: `Panel` and `Chip` in `App/Theme.swift` are copies of LightPod's `Sources/LightPod/Theme.swift` and `Controls.swift`, and the stage gradient follows its `LightPodApp.swift`. The applet matches LightSwitch in its white state (commit 7a4424a): a white ring with the red / blue split and a white glow, translucent glass discs and cards (`glassPanel` 0.87, `glassRaised` 0.77 since 2026-12-17, two steps less see-through), and every button is one `PillButton` (LightSwitch's `PillLabel`: monospaced caps with the split, thin outline pill; the same in LightPod); icons are thin outline `NeonIcon`s. No green anywhere: blue marks a live status. LightPod is not a dependency, so either app can change without the other.
- 2026-12-16: one proof record per proof folder (the folder is the record id). A new writing's name skips any title whose `.pages` file or proof folder already exists, so a new writing never appends to an older log of the same name.
- 2026-12-16: keys and flags in the library are totals over every session of the log (from SUMMARY lines, plus the running session); words are the latest reading.
- 2026-12-16: the last seconds before a close were lost, because text was only read every interval. Reads now also come 1.5 s after the last key (at least every 5 s while typing), at once on a Command chord, on leaving or quitting Pages and on quitting LightWrite (which waits up to 5 s for that read). The timing lives in `PollScheduler` (unit tested). Reading the Command flag is the one widening of the privacy rule: it never reads which key.
- 2026-12-16: keys are counted up to the moment a read starts, so keys pressed during a read go to the next one; keys pressed after the last read of a document that then closes go on a `FINAL-UNREAD` line rather than being dropped. `active` became interval-long stretches with keys, so faster reads do not inflate it. Log format and hash chain are otherwise unchanged; old logs still verify.
- 2026-12-17: Pages is resolved at each use (`PagesApp` in LightWriteCore, unit tested): a running Pages wins, Creator Studio (`com.apple.Pages`, 16.0) before the old iWork Pages (`com.apple.iWork.Pages`); with neither running, the installed Creator Studio, else the old one. AppleScript addresses it by bundle id (`tell application id`), since both apps are called Pages. Their scripting dictionaries are identical (`sdef` output byte for byte). The Automation grant is per target app, so the first read of Creator Studio asks again. The applet is about 15% larger (368 pt wide, 240 pt ring, text 1 pt up).
- 2026-12-17: camera evidence photos, off by default. The schedule is checked on each key rather than by a timer, so a photo is only ever taken while typing; the gap restarts after each photo and when the last watch ends. A photo goes into every watched log, each with its own key count. A missing camera is logged rather than replaced by another one, so the log names the camera that was chosen. The app is not sandboxed and has no hardened runtime, so `NSCameraUsageDescription` in Info.plist is all macOS needs; no entitlement.
- 2026-12-16: the New writing window is skipped when LightWrite is opened as a login item (or within two minutes of boot), so login stays quiet.
