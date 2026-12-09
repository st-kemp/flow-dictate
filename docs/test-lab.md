# Test Lab

Settings › **Developer · Test Lab** in the app. It shows one script at a time in large type. Read it aloud exactly as
written, including the spoken cues ("um", "no wait", "scratch that", "comma", "new paragraph"). Tap **Record**, read,
tap **Stop**. Each recording is saved with the raw transcript, every cleanup engine's output, the final text, timings,
style, device and build. You can self-grade each one (Pass / Partial / Fail plus a note).

Results are saved in `Documents/test-lab-results.json` (Files › On My iPhone › Flow Dictate). **Export results**
shares that JSON plus a readable Markdown summary. **Copy results to clipboard** copies the JSON. **Clear results**
deletes everything. Test Lab recordings don't go to the keyboard, the clipboard handoff or History.

## Scripts

`App/TestLabScripts.json` (bundled with the app):

```json
{ "version": 2,
  "prompts": [ { "id": "corr-003",            // stable case id (golden-set style: fill, stut, corr, scr, punc, num, list, long, mail, casu)
                 "slug": "correct-number",     // old readable id
                 "title": "Correction: number",
                 "tags": ["self-correction", "number", "money"],
                 "script": "the price is 49 dollars no wait 59 dollars",   // read aloud exactly
                 "expected": "The price is 59 dollars.",                   // ideal cleaned output
                 "benchId": "12" } ] }                                      // case id in flowcleanup-bench-v2, if any
```

## Export schema (schemaVersion 2)

```json
{
  "schemaVersion": 2,
  "exportedAt": "2026-12-09T02:00:00Z",
  "app":    { "version": "3.0", "build": "3", "commit": "abc1234", "aiAvailable": "yes", "aiAvailability": "..." },
  "device": { "model": "iPhone18,2", "systemName": "iOS", "systemVersion": "26.1", "locale": "en_US" },
  "results": [ {
    "id": "UUID", "promptId": "corr-003", "attempt": 1, "recordedAt": "ISO-8601",
    "tags": ["..."], "script": "...", "expected": "...",
    "raw": "speech transcript",
    "rules": "rule-based cleanup",
    "final": "text that would be inserted",
    "engine": "apple-fm",                 // engine that produced "final": "rules" | "apple-fm" | later "onboard-llm"
    "engineOutputs": [                     // every engine that ran on this recording, in order
      { "engine": "rules",    "text": "...", "status": "ok", "seconds": 0.01 },
      { "engine": "apple-fm", "text": "... or null if unusable", "status": "why it was used or rejected", "seconds": 2.3 }
    ],
    "usedAI": true, "aiStatus": "...", "aiCleanupEnabled": true, "spokenPunctuation": true,
    "style": "casual",                     // veryCasual | casual | professional | formal
    "speechSeconds": 6.2, "cleanupSeconds": 2.4,
    "grade": "pass | partial | fail | null", "note": ""
  } ]
}
```

Engines sit behind the `CleanupEngine` protocol (`App/CleanupEngine.swift`). A later build can add an
`onboard-llm` engine and run the same prompts through more than one engine. Each one then adds an `engineOutputs` entry.

## Schema v4 (v4.0)

- Every recording runs **every** cleanup engine (rules, onboard-llm, apple-fm) one after the other; the selected engine still decides
  the text shown. `engineOutputs[]` has one entry per engine: `text` (null = fell back to rules), `status`, `seconds`, and `detail`
  (onboard-llm: model, backend metal/cpu, guard ok or reasons, tokensOut, prefillMs, generateMs, loadMs, prefixCached, chunks,
  modelChunks, fallback).
- Each result has `benchId` (from the prompt) so the box eval can score it; `app` adds onboardModel, onboardModelReady, llamaCompiled,
  whisperCompiled; `settings.speechEngine` is apple-speech, whisper-small or whisper-base.
- Box eval scoring: `python3 tools/testlab_to_eval.py export.json --score` writes per-engine outputs keyed by golden id (bench-v2:N)
  and scores them with flowdictate-evals' score_cleanup.py on just the recorded cases.

## Grading

```sh
python3 tools/grade_testlab.py FlowDictate-TestLab-<date>.json --scripts App/TestLabScripts.json --out graded.json
```

This grades every engine output and the final text as Pass / Partial / Fail, using word similarity plus the layout of
paragraphs and list lines. It also reports how much of the expected text was kept, and flags recordings where the
speech transcript itself lost words.


## Schema v3 (build with the settings below)

Additions, all optional so v2 files still parse:

- top level: `settings`: recognition and cleanup settings at export time, as strings
  (`appleAutoPunctuation` on/off, `boostQuietSpeech`, `voiceProcessing`, `contextualStrings` (count), `sessionMinutes`,
  `cleanupEngine`, `speechEngine`, `saveAudio`).
- per result: `settings` (the settings in effect for that recording; `finalGain` is the quiet-speech gain reached) and
  `audioFile` (name of the .m4a in Documents/test-lab-audio, when audio saving was on).

### Raw audio

Settings › Developer › **Save audio in Test Lab** (or the toggle on the Test Lab screen), off by default. Each recording is
written as `Documents/test-lab-audio/<promptId>-<attempt>.m4a`, the untouched microphone signal (before the quiet-speech gain), so the same
speech can be re-run through other speech engines later (Whisper etc). **Export audio** on the Test Lab screen shares the files.
