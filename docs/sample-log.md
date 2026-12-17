# Sample log

This is a synthetic log, made up to show the format. It is not anyone's real writing. The hashes are real: the chain below verifies with LightWrite's **Verify a log...** action (or `pageswatch --verify`), and changing any character in any line breaks it from that line onwards.

```
2026-12-16T09:30:00+00:00 | START | doc=Sample Essay.pages | path=/Users/you/Documents/Sample Essay.pages | interval=20s | keys=pages-only | 6aa9efd46deaa16f
2026-12-16T09:30:20+00:00 | words=14 | chars=79 | delta=+14 | keys=88 | BASELINE | 53335a89d83c31fb
2026-12-16T09:30:40+00:00 | words=31 | chars=176 | delta=+17 | keys=96 | - | 6926938215fb642c
2026-12-16T09:31:00+00:00 | words=52 | chars=292 | delta=+21 | keys=122 | - | d450b986982f6dcc
2026-12-16T09:31:20+00:00 | words=52 | chars=292 | delta=+0 | keys=0 | - | 9a6ff77543a5ab6e
2026-12-16T09:31:40+00:00 | words=49 | chars=276 | delta=-3 | keys=14 | - | 9bdb0be269b210b8
2026-12-16T09:32:00+00:00 | words=71 | chars=399 | delta=+22 | keys=131 | - | b523540566fac739
2026-12-16T09:32:20+00:00 | words=212 | chars=1186 | delta=+141 | keys=3 | PASTE-SIZED JUMP | a76eb1a1b5e20740
2026-12-16T09:32:40+00:00 | words=212 | chars=1186 | delta=+0 | keys=0 | - | 19bb6b7ed9db9f8a
2026-12-16T09:33:00+00:00 | words=236 | chars=1321 | delta=+24 | keys=139 | - | 89441ad30ab76d4c
2026-12-16T09:33:07+00:00 | words=- | chars=- | delta=- | keys=17 | FINAL-UNREAD | f2b2936fcd7812c6
SUMMARY | stopped=document closed or Pages quit | d15af5b1dcf700a4
SUMMARY | start=2026-12-16T09:30:00+00:00 | end=2026-12-16T09:33:07+00:00 | ec4a7b16b9628748
SUMMARY | elapsed=187s | active=160s (intervals with keystrokes x interval) | 2c8e60d8438123db
SUMMARY | keystrokes=610 | snapshots=7 | flags=1 | 1665f43e69283255
SUMMARY | log_folder=/Users/you/LightWrite-Logs/Sample Essay | 5c4c9f104a6ddcec
SUMMARY | final_hash=f2b2936fcd7812c6 | b5d37f30ed4f49a0
```

## Reading it

- **START** records the document and where it lives, the polling interval, and whether keys are counted (`pages-only` means only while Pages is the front app).
- Each **poll line** gives the word and character counts, the change since the last reading (`delta`), the number of keys pressed in Pages since the last reading (`keys`, a count only, never which keys), a flag (`-` for none) and the line's hash.
- **BASELINE** is the first reading of a document.
- **PASTE-SIZED JUMP** (09:32:20): 141 words appeared in one reading against 3 keys, which typing cannot explain. The log does not say where the text came from, only that it arrived in a block.
- A line with `delta=-3` (09:31:40) is a deletion: the text shrank. Real drafting has these, and so do the snapshots LightWrite keeps beside the log.
- A **flat reading with `keys=0`** (09:31:20, 09:32:40) is a pause: no change and no keys.
- **TEXT-CHANGED-NO-KEYS** (not shown here) marks a reading where the text changed with no keys pressed at all.
- **FINAL-UNREAD** (09:33:07) means the document closed before LightWrite could read it again. The 17 keys pressed since the last good reading are kept, but the text itself could not be read.
- **SUMMARY** lines close the log. `final_hash` is the hash of the last line before the summary.
- Every line ends with a hash of the previous hash plus that line's text, so the log is tamper-evident. It is not proof of authorship: it records how a document grew while Pages was in front, and it cannot show who was at the keyboard.
