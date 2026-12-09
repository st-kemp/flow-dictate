# FlowDictate — Project Handoff

*Written Wednesday Dec 9, 2026, ~9:05 AM CST (Central). Everything below was checked against the files on the box at that time unless it says otherwise.*

---

## 0. TL;DR for the next model

- **What it is:** FlowDictate is a free, personal iPhone keyboard app for smart dictation. It removes ums and stutters, applies spoken corrections ("no wait", "actually maybe"), and formats the text. Everything runs on the phone and costs nothing.
- **Latest committed code:** `main` = **eebc096** (Dec 9, 08:56 CST). It's pushed, and `origin/main` is the same commit. The project version is still 4.1 (build 5). Stephen last got the **v4 IPA (f0311a9)**. No v4.1 IPA exists yet, because GitHub macOS runners wouldn't pick up queued jobs this morning.
- **Accuracy, golden-v2 held-out (168 unseen cases), match-only PASS:** rules 71.4% → v4 config 76.8% → **best 80.4%** (rules-v5 → Qwen2.5-1.5B, prompt v5 + allowed-words grammar → guard v3). The 95% goal is far off. The realistic targets are about 85% for tonight's build and about 90% within a week.
- **In progress right now:**
  1. The **v4.2 "everything" build**, for Stephen's test tonight. Target: ready by about 6 PM CST.
  2. The **custom 1.5B LoRA fine-tune**. It has been trained and exported to GGUF, and its held-out eval was running at 400/487 cases when this was written.
- **Hard rules:**
  - Don't push outside st-kemp/flow-dictate.
  - No new accounts, no money, no contacting anyone without Stephen's explicit OK.
  - Never mention "Wispr" publicly.
  - Only one model job at a time on the box, which has 15 GB of RAM.

---

## 1. Overview & constraints

| Item | Detail |
|---|---|
| Owner | Stephen Kemp, Austin TX, **America/Chicago (CST, UTC-6)** |
| Phone | iPhone 17 Pro Max, iOS 26, Apple Intelligence available |
| Hardware/dev | **No Mac.** Windows laptop, USB to iPhone |
| Budget | **$0** |
| Install | **Sideloadly** on Windows with a **free Apple ID**. Apps expire after **7 days** and must be re-signed (settings are kept) |
| Build | **GitHub Actions** macOS runners → unsigned/ad-hoc IPA artifact. Repo **https://github.com/st-kemp/flow-dictate** (branch `main`). The `gh` CLI on the box is logged in as st-kemp |
| Privacy | Everything is on-device. No server |
| Branding | Pitch it as a generic smart dictation app. **Never mention "Wispr"/Wispr Flow publicly.** The UI mimics that style (dark QWERTY, hamburger styles menu, white record circle) under our own name |

**Stephen's priorities, in order:**
1. **Accuracy over speed.** "Slow and accurate" beats "fast and inaccurate".
2. **Spoken self-corrections must be applied.** Example: "I'm thinking we could go for dinner this Tuesday actually maybe Wednesday ... Italian place actually ... German restaurant instead" should come out as "I'm thinking we could go for dinner Wednesday. How does 8:30 PM sound at the German restaurant? Does that work for you?".
3. **Text auto-inserts into the selected field** in the host app, without switching apps.
4. **A History log.**

**What Stephen wants:** the app feels slow (not a dealbreaker), and quiet or whispered speech should be captured better. He also asked whether the "no invented words" lock is too strict. He wants the AI to be able to fix likely mishearings within reason. That's the **"AI edit freedom"** setting: Strict / **Balanced (default)** / Loose.

**Usage warning:** Stephen is running out of Grok Bot usage. Keep tool calls lean, and batch reads.

---

## 2. Architecture

```
Any host app  ──►  Flow keyboard extension (UIKit)   ──Dictate──►  Flow Dictate app (SwiftUI)
                       ▲                                                │ AVAudioEngine mic tap
                       │  result text                                   ▼
                       └──── App Group / per-result files / Darwin / poll / pasteboard ◄── Speech → cleanup pipeline
```

**Keyboard ↔ app.** iOS keyboards can't use the microphone. So the first Dictate opens `flowdictate://dictate`, and the app starts a **background audio session** (`UIBackgroundModes: audio`). After that, later Dictate taps record in place. Stephen confirmed on Dec 9 that recording in place works and no longer bounces to the app.

**Result hand-off.** Free-account signing may not provision the App Group `group.<BUNDLE_ID_BASE>`. To survive that, there are several layers:
- runtime App Group discovery
- Darwin ping/pong notifications
- a heartbeat
- **per-result files `result-<id>.json`** in the shared container (added in 8407465, because the 2 s heartbeat's read-modify-write could overwrite `app.json`)
- **keyboard polling every 0.5 s**
- insert verification through `documentContextBeforeInput`
- a visible **Insert** button and a menu item **"Insert last result"**
- the pasteboard fallback, which needs keyboard Full Access

See `docs/app-groups-sideloading.md`.

**Auto-return to the host app.** This uses private APIs (`_hostBundleID`, LSApplicationWorkspace, URL-scheme table), all runtime-guarded. **It's unverified.** See `docs/engines-and-return.md`.

**Speech engines** (`App/SpeechEngine.swift`):
- **Apple Speech**, on-device (`SFSpeechRecognizer`). `addsPunctuation` defaults to **off**.
  - `TranscriptAccumulator` handles iOS 18+ segment resets and cumulative replays.
  - A software **gain normalizer** boosts quiet speech.
  - Optional voice processing.
  - `contextualStrings` for custom vocabulary.
- **Whisper mode**, WhisperKit small.en (about 217 MB) or base.en, downloaded on first use. It falls back to Apple Speech if the wait cap is hit: 3 s while downloading, 20 s otherwise.

**Cleanup pipeline**, in order:
1. **FlowCleanup rules**, Swift package `Packages/FlowCleanup` ("rules-v5").
2. **Onboard LLM (default):** Qwen2.5-1.5B-Instruct **Q4_K_M** via llama.cpp (`mattt/llama.swift` **3.1.1**).
   - Downloaded in the app from Hugging Face: `Qwen/Qwen2.5-1.5B-Instruct-GGUF`, about **1.12 GB**, sha256 `6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e`.
   - A **0.5B** option exists: sha256 `74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db`.
   - Alternatives: **Apple Foundation Models** (iOS 26 + Apple Intelligence) or **rules only**.
3. **Guard v3** (`OutputGuard.checkV3`): rejects model output that's empty, reads like a chat reply, adds or drops too many words, leaves correction residue, rewords question openers, or loses question marks. If it's rejected, the rules text is used.
4. **PostPolish.**

**Backend policy** (`LLMBackendPolicy`):
- **Keyboard sessions are CPU-only.** Background apps can't use Metal, and that's the main cause of the slowness and timeout risk.
- In-app sessions use Metal in the foreground.
- v4.1 keeps the backend "sticky" per session and keeps the model warm.
- The deadline starts **after** the warm-up load (335e330).
- There's an **overall cleanup budget**: 30 s on Metal, 45 s on CPU (bedbb9b).
- "Use basic cleanup now" stops generation at the next token (63ecbb9).
- When the app falls back to rules, a **visible fallback note** appears in the app header and on the keyboard.

**Allowed-words grammar.** `AllowedWordsGrammar.swift` builds a per-dictation GBNF. It was wired into the llama.cpp sampler in 089b3e2. It doesn't change the pass rate, but it makes invented words impossible.

---

## 3. Repo map (key files)

**App repo `/workspace/dictation-app`:**

| Path | What |
|---|---|
| `App/DictationController.swift` | Audio session, engine, recognition segments, background |
| `App/TextPipeline.swift` | rules → LLM → guard → polish orchestration |
| `App/OnboardLLMEngine.swift`, `App/LlamaRunner.swift` | Qwen via llama.cpp, timeouts, backend |
| `App/ModelStore.swift` | Model download, sha256 verify, import (URLs and checksums) |
| `App/LLMPolisher.swift` | Apple Foundation Models |
| `App/AppleSpeechEngine.swift`, `App/WhisperSpeechEngine.swift`, `App/SpeechEngine.swift` | Speech engines |
| `App/TestLabView.swift`, `App/TestLabScripts.json` | Test Lab |
| `App/HistoryView.swift`, `Shared/HistoryStore.swift` | History log |
| `App/DiagnosticsView.swift`, `Shared/Diagnostics.swift` | Diagnostics report, hand-off log |
| `App/HostReturn.swift` | Private-API return to host app (unverified) |
| `Keyboard/KeyboardViewController.swift`, `Keyboard/AppOpener.swift` | Keyboard UI, opening the app, insert and polling |
| `Shared/SharedStore.swift`, `Shared/DarwinNotifications.swift` | Cross-process hand-off |
| `Packages/FlowCleanup/Sources/FlowCleanup/` | `Rules.swift`, `TextCleaner.swift`, `SelfCorrections.swift`, `Numbers.swift`, `TranscriptAccumulator.swift`, `GainNormalizer.swift`, `ChunkJoin.swift`, `OutputGuard.swift`, `OutputGuardV2.swift` (checkV3), `LLMPromptV4.swift`, `LLMPromptV5.swift`, `AllowedWordsGrammar.swift`, `LLMBackendPolicy.swift`, `PostPolish.swift` |
| `Packages/FlowCleanup/Sources/FlowCleanup/EditFreedom.swift`, `EditFreedomGuard.swift`, `WordDiff.swift` | **Untracked (in progress for v4.2):** AI edit freedom levels (Strict/Balanced/Loose, default Balanced, with Soundex/Levenshtein "sound-alike" substitutions, 15% changed-word cap) and the word-diff for History |
| `Config/Shared.xcconfig` | All identifiers: `BUNDLE_ID_BASE`, keyboard = `.keyboard`, `APP_GROUP_ID = group.$(BUNDLE_ID_BASE)`, URL scheme |
| `project.yml` | XcodeGen spec. `MARKETING_VERSION 4.1`, `CURRENT_PROJECT_VERSION 5`. The .xcodeproj isn't committed |
| `.github/workflows/build.yml`, `simulator-test.yml` | "Build IPA" and "Simulator test" (now on **macos-26**; strict gate so UI test failures fail the job) |
| `tools/grade_testlab.py`, `tools/testlab_to_eval.py` | Grade a Test Lab export, and convert it to eval cases |
| `docs/` | `app-groups-sideloading.md`, `engines-and-return.md`, `test-lab.md` (export schemas) |
| `README.md` | User-facing overview, install, limitations |

**Evals repo `/workspace/flowdictate-evals/`** (local, not pushed):

| Path | What |
|---|---|
| `EVALS.md` | Scoreboards, including the "Phase 2: held-out pass rate (golden-v2)" table |
| `PROGRESS.md` | Evals work log, including the 1.5B LoRA status |
| `results/history.json` | One row per scored configuration over time |
| `golden/cases.jsonl` (dev, 292 + device), `golden/heldout/heldout.jsonl` (168) | Golden sets. Golden-v2 has 318 dev+device cases and 168 held-out. The device case `d-corr-dinner-1` is in `cases.jsonl` |
| `tools/pipeline_v2.py`, `score_v2.py`, `reguard.py`, `guard.py`, `grammar.py`, `cleanup_prompt.py` | Run and score pipeline configs |
| `tools/judge.py`, `validate_judge.py` | Qwen3-4B judge (77.5% agreement with 40 hand labels, conservative) |
| `tools/phase2_chain5.sh` | 1.5B LoRA → GGUF export → held-out eval, resumable (rerun to continue) |
| `tools/ft/train_lora.py` | CPU LoRA training (`--lowmem`: bf16 frozen base, bs 4, maxlen 448, checkpoint every 25 steps) |
| `tools/ft/export_gguf.sh` | Merge the adapter and quantize to Q4_K_M |
| `work/ft/train3.jsonl` | Fine-tune data v3: 6,000 pairs, including run-on and email-layout generators. Held-out overlap 0 |
| `work/ft/lora3-1.5b/` | LoRA adapter and checkpoints |
| `models/llm/` | GGUFs, including `qwen2.5-1.5b-flowft3-q4_k_m.gguf` (custom 1.5B, 986 MB, sha256 `66132976ce1a9fa1632d8b88360436bd1fa0331534b815109e8a4de58703932c`) and `qwen2.5-0.5b-flowft2-q4_k_m.gguf` (398 MB) |
| `.venv-cohere/` | Python env for training |
| `engines/llama.cpp/cmake-out/` | llama.cpp build (named so it survives a box replacement) |
| `patches/README.md`, `patches/flowcleanup-phase2-rules-and-guard.diff` | Phase-2 app patch. It targeted f0311a9 and **has since been applied** in v4.1 (027cd93) |
| `docs/` | `engines.md`, `llm-integration.md`, `personalization.md`, `phase2-notes.md`, `phase2-results.md` |

**Artifacts `/workspace/dictation-app-artifacts/`:**
- `v4/` has the v4 IPA and `PROGRESS.md`, the app-side progress log. **Read it for the latest app status.**
- `testlab-run1/` and `testlab-v4/` hold the Test Lab exports and `graded.md` scorecards.
- `review-meta-muse-027cd93.md` is the outside code review.
- `sim-test/` has the Simulator test outputs.

---

## 4. How to build and install

**Build the IPA** (no Mac needed):
1. Push to `main` in st-kemp/flow-dictate, or run **Actions → Build IPA → Run workflow**.
   - Steps: newest Xcode → `swift test` for FlowCleanup → `xcodegen generate` → unsigned `xcodebuild archive` → package.
2. Download the **FlowDictate-ipa** artifact. Inside:
   - `FlowDictate.ipa`: ad-hoc signed, **with** the App Group entitlement. **Use this one.**
   - `FlowDictate-unsigned.ipa`: a fallback.
3. Also run **Simulator test**. Since bedbb9b it's a strict gate, so a UI test failure fails the job.
4. Check the runs:
   ```bash
   gh run list -R st-kemp/flow-dictate -L 10
   gh run download <run-id> -R st-kemp/flow-dictate -n FlowDictate-ipa -D /workspace/dictation-app-artifacts/<version>/
   ```
   - **This morning's problem:** jobs on both macos-15 and macos-26 sat queued for about 15 minutes and were then cancelled ("job was not acquired by Runner"). Workflows were moved to macos-26 in 089b3e2. If this happens again, re-run later.

**Copy to Stephen's laptop** (the one in Downloads is `C:\Users\steph\Downloads\FlowDictate-v4.ipa`). Use CopyFromBox with his machine id, or ask the parent to deliver the file.

**Install with Sideloadly (Windows):**
1. Drag the IPA into Sideloadly, enter the Apple ID, and click Start.
2. On the iPhone, enable Developer Mode and trust the developer app.
3. In the app, tap **Download** on the welcome screen to fetch the 1.1 GB Qwen model.
4. Add the Flow keyboard and turn on **Allow Full Access**.
5. Re-sign every 7 days.

**Package unit tests (Linux):**
`swift test --package-path Packages/FlowCleanup`. Swift isn't on PATH on the box right now; it's installed per user and has disappeared after box replacements before.

---

## 5. Current state & version history

| Commit | Version | Contents |
|---|---|---|
| 8155a83 / 9244f5e | v3 | Full transcript across pauses, chunked AI cleanup, QWERTY keyboard, Test Lab, History, auto-insert sessions |
| b0af5e2 | | Fixes from Test Lab run 1: quiet-speech capture, diagnostics, host return |
| 9f415ee, 7bb2834 | | Rules gaps (clause-restart corrections, numbers to digits), OutputGuard |
| 7515e3b … c516978 | v4.0 (4) | Onboard Qwen LLM engine (llama.swift 3.1.1), model download/verify, Whisper mode, Test Lab runs every engine |
| **f0311a9** | **v4.0** | Model warm-up for the state the app will dictate in. **Last IPA Stephen has:** `/workspace/dictation-app-artifacts/v4/FlowDictate.ipa`, 5,495,818 bytes |
| 8407465 | | **Keyboard result hand-off fix:** per-result files, keyboard polling, insert verification, visible Insert button, hand-off log. Rules for "actually maybe Y" and "... instead" corrections (the dinner sentence). Wording guard |
| 027cd93 | v4.1 (5) | Prompt v5, guard v3, rules-v5, sticky per-session LLM backend |
| 335e330 | | Onboard deadline starts after the warm-up load (cold-start timeout) |
| bedbb9b | | Review fixes: overall cleanup budget, visible fallback note, Whisper wait cap, strict Simulator CI gate, no duplicate-prone insert retries |
| ecb5055 | | Chunk joins keep one space (no paragraph break); "no way" (misheard "no wait") is a correction marker |
| 089b3e2 | | CI on macos-26; **allowed-words grammar wired** into the sampler; v4 migration waits for the model download; CI-only hand-off seed + Simulator UI test |
| 6315e6f | | Rules: "maybe we could try X or actually no let's do Y" drops the earlier suggestion (Test Lab long-003 / g057) |
| 63ecbb9 | | "Use basic cleanup now" button |
| eebc096 | | README update |
| d05cb7d | | CI runners switched to macos-15-intel |
| **b35bcc2** | | WIP AI edit freedom library (Strict/Balanced/Loose guard, SoundAlike, word diff). Library only, not wired into app/Settings. Default Strict. Package tests 80/80 pass |

**Update from the app worker, 9:17 AM CST Dec 9:**
- The three EditFreedom files are now committed on main (b35bcc2). They compile and the 80 package tests pass. Not wired into OnboardLLMEngine, Settings or History yet, and Strict vs Balanced has not been scored.
- **No v4.1 IPA exists yet.** Every Build IPA / Simulator run since 7:20 AM CST was cancelled by GitHub ("job was not acquired by Runner of type hosted") after about 15 min queued, on macos-15 and macos-26. The workflows now use macos-15-intel (d05cb7d); both runs for d05cb7d were **in progress** at 9:17 AM CST: Build IPA 48333960273, Simulator test 48333959843.
- Done since v4.0 (pushed): keyboard hand-off fix (8407465), prompt v5 / guard v3 / rules-v5 (027cd93), cold-start deadline fix (335e330), review fixes (bedbb9b), chunk join + "no way" marker (ecb5055), grammar wired into sampler + migration waits for download + CI hand-off seed/UI test (089b3e2), "or actually no let's" correction (6315e6f), "Use basic cleanup now" (63ecbb9).
- Not done: v4.1 IPA download, AI edit freedom wiring/scoring, 0.5B-for-keyboard decision (recommendation: keep 1.5B; no device CPU timing exists, all Test Lab v4 runs were Metal), custom fine-tune (not wired; decision left to the parent).
- Test Lab v4 graded: /workspace/dictation-app-artifacts/testlab-v4/graded.md.

**v4.2 "everything" build**, for Stephen's test tonight. Target: ready by about 6 PM CST.
  2. The **custom 1.5B LoRA fine-tune**. It has been trained and exported to GGUF, and its held-out eval was running at 400/487 cases when this was written.
- **Hard rules:**
  - Don't push outside st-kemp/flow-dictate.
  - No new accounts, no money, no contacting anyone without Stephen's explicit OK.
  - Never mention "Wispr" publicly.
  - Only one model job at a time on the box, which has 15 GB of RAM.

---

## 1. Overview & constraints

| Item | Detail |
|---|---|
| Owner | Stephen Kemp, Austin TX, **America/Chicago (CST, UTC-6)** |
| Phone | iPhone 17 Pro Max, iOS 26, Apple Intelligence available |
| Hardware/dev | **No Mac.** Windows laptop, USB to iPhone |
| Budget | **$0** |
| Install | **Sideloadly** on Windows with a **free Apple ID**. Apps expire after **7 days** and must be re-signed (settings are kept) |
| Build | **GitHub Actions** macOS runners → unsigned/ad-hoc IPA artifact. Repo **https://github.com/st-kemp/flow-dictate** (branch `main`). The `gh` CLI on the box is logged in as st-kemp |
| Privacy | Everything is on-device. No server |
| Branding | Pitch it as a generic smart dictation app. **Never mention "Wispr"/Wispr Flow publicly.** The UI mimics that style (dark QWERTY, hamburger styles menu, white record circle) under our own name |

**Stephen's priorities, in order:**
1. **Accuracy over speed.** "Slow and accurate" beats "fast and inaccurate".
2. **Spoken self-corrections must be applied.** Example: "I'm thinking we could go for dinner this Tuesday actually maybe Wednesday ... Italian place actually ... German restaurant instead" should come out as "I'm thinking we could go for dinner Wednesday. How does 8:30 PM sound at the German restaurant? Does that work for you?".
3. **Text auto-inserts into the selected field** in the host app, without switching apps.
4. **A History log.**

**What Stephen wants:** the app feels slow (not a dealbreaker), and quiet or whispered speech should be captured better. He also asked whether the "no invented words" lock is too strict. He wants the AI to be able to fix likely mishearings within reason. That's the **"AI edit freedom"** setting: Strict / **Balanced (default)** / Loose.

**Usage warning:** Stephen is running out of Grok Bot usage. Keep tool calls lean, and batch reads.

---

## 2. Architecture

```
Any host app  ──►  Flow keyboard extension (UIKit)   ──Dictate──►  Flow Dictate app (SwiftUI)
                       ▲                                                │ AVAudioEngine mic tap
                       │  result text                                   ▼
                       └──── App Group / per-result files / Darwin / poll / pasteboard ◄── Speech → cleanup pipeline
```

**Keyboard ↔ app.** iOS keyboards can't use the microphone. So the first Dictate opens `flowdictate://dictate`, and the app starts a **background audio session** (`UIBackgroundModes: audio`). After that, later Dictate taps record in place. Stephen confirmed on Dec 9 that recording in place works and no longer bounces to the app.

**Result hand-off.** Free-account signing may not provision the App Group `group.<BUNDLE_ID_BASE>`. To survive that, there are several layers:
- runtime App Group discovery
- Darwin ping/pong notifications
- a heartbeat
- **per-result files `result-<id>.json`** in the shared container (added in 8407465, because the 2 s heartbeat's read-modify-write could overwrite `app.json`)
- **keyboard polling every 0.5 s**
- insert verification through `documentContextBeforeInput`
- a visible **Insert** button and a menu item **"Insert last result"**
- the pasteboard fallback, which needs keyboard Full Access

See `docs/app-groups-sideloading.md`.

**Auto-return to the host app.** This uses private APIs (`_hostBundleID`, LSApplicationWorkspace, URL-scheme table), all runtime-guarded. **It's unverified.** See `docs/engines-and-return.md`.

**Speech engines** (`App/SpeechEngine.swift`):
- **Apple Speech**, on-device (`SFSpeechRecognizer`). `addsPunctuation` defaults to **off**.
  - `TranscriptAccumulator` handles iOS 18+ segment resets and cumulative replays.
  - A software **gain normalizer** boosts quiet speech.
  - Optional voice processing.
  - `contextualStrings` for custom vocabulary.
- **Whisper mode**, WhisperKit small.en (about 217 MB) or base.en, downloaded on first use. It falls back to Apple Speech if the wait cap is hit: 3 s while downloading, 20 s otherwise.

**Cleanup pipeline**, in order:
1. **FlowCleanup rules**, Swift package `Packages/FlowCleanup` ("rules-v5").
2. **Onboard LLM (default):** Qwen2.5-1.5B-Instruct **Q4_K_M** via llama.cpp (`mattt/llama.swift` **3.1.1**).
   - Downloaded in the app from Hugging Face: `Qwen/Qwen2.5-1.5B-Instruct-GGUF`, about **1.12 GB**, sha256 `6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e`.
   - A **0.5B** option exists: sha256 `74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db`.
   - Alternatives: **Apple Foundation Models** (iOS 26 + Apple Intelligence) or **rules only**.
3. **Guard v3** (`OutputGuard.checkV3`): rejects model output that's empty, reads like a chat reply, adds or drops too many words, leaves correction residue, rewords question openers, or loses question marks. If it's rejected, the rules text is used.
4. **PostPolish.**

**Backend policy** (`LLMBackendPolicy`):
- **Keyboard sessions are CPU-only.** Background apps can't use Metal, and that's the main cause of the slowness and timeout risk.
- In-app sessions use Metal in the foreground.
- v4.1 keeps the backend "sticky" per session and keeps the model warm.
- The deadline starts **after** the warm-up load (335e330).
- There's an **overall cleanup budget**: 30 s on Metal, 45 s on CPU (bedbb9b).
- "Use basic cleanup now" stops generation at the next token (63ecbb9).
- When the app falls back to rules, a **visible fallback note** appears in the app header and on the keyboard.

**Allowed-words grammar.** `AllowedWordsGrammar.swift` builds a per-dictation GBNF. It was wired into the llama.cpp sampler in 089b3e2. It doesn't change the pass rate, but it makes invented words impossible.

---

## 3. Repo map (key files)

**App repo `/workspace/dictation-app`:**

| Path | What |
|---|---|
| `App/DictationController.swift` | Audio session, engine, recognition segments, background |
| `App/TextPipeline.swift` | rules → LLM → guard → polish orchestration |
| `App/OnboardLLMEngine.swift`, `App/LlamaRunner.swift` | Qwen via llama.cpp, timeouts, backend |
| `App/ModelStore.swift` | Model download, sha256 verify, import (URLs and checksums) |
| `App/LLMPolisher.swift` | Apple Foundation Models |
| `App/AppleSpeechEngine.swift`, `App/WhisperSpeechEngine.swift`, `App/SpeechEngine.swift` | Speech engines |
| `App/TestLabView.swift`, `App/TestLabScripts.json` | Test Lab |
| `App/HistoryView.swift`, `Shared/HistoryStore.swift` | History log |
| `App/DiagnosticsView.swift`, `Shared/Diagnostics.swift` | Diagnostics report, hand-off log |
| `App/HostReturn.swift` | Private-API return to host app (unverified) |
| `Keyboard/KeyboardViewController.swift`, `Keyboard/AppOpener.swift` | Keyboard UI, opening the app, insert and polling |
| `Shared/SharedStore.swift`, `Shared/DarwinNotifications.swift` | Cross-process hand-off |
| `Packages/FlowCleanup/Sources/FlowCleanup/` | `Rules.swift`, `TextCleaner.swift`, `SelfCorrections.swift`, `Numbers.swift`, `TranscriptAccumulator.swift`, `GainNormalizer.swift`, `ChunkJoin.swift`, `OutputGuard.swift`, `OutputGuardV2.swift` (checkV3), `LLMPromptV4.swift`, `LLMPromptV5.swift`, `AllowedWordsGrammar.swift`, `LLMBackendPolicy.swift`, `PostPolish.swift` |
| `Packages/FlowCleanup/Sources/FlowCleanup/EditFreedom.swift`, `EditFreedomGuard.swift`, `WordDiff.swift` | **Untracked (in progress for v4.2):** AI edit freedom levels (Strict/Balanced/Loose, default Balanced, with Soundex/Levenshtein "sound-alike" substitutions, 15% changed-word cap) and the word-diff for History |
| `Config/Shared.xcconfig` | All identifiers: `BUNDLE_ID_BASE`, keyboard = `.keyboard`, `APP_GROUP_ID = group.$(BUNDLE_ID_BASE)`, URL scheme |
| `project.yml` | XcodeGen spec. `MARKETING_VERSION 4.1`, `CURRENT_PROJECT_VERSION 5`. The .xcodeproj isn't committed |
| `.github/workflows/build.yml`, `simulator-test.yml` | "Build IPA" and "Simulator test" (now on **macos-26**; strict gate so UI test failures fail the job) |
| `tools/grade_testlab.py`, `tools/testlab_to_eval.py` | Grade a Test Lab export, and convert it to eval cases |
| `docs/` | `app-groups-sideloading.md`, `engines-and-return.md`, `test-lab.md` (export schemas) |
| `README.md` | User-facing overview, install, limitations |

**Evals repo `/workspace/flowdictate-evals/`** (local, not pushed):

| Path | What |
|---|---|
| `EVALS.md` | Scoreboards, including the "Phase 2: held-out pass rate (golden-v2)" table |
| `PROGRESS.md` | Evals work log, including the 1.5B LoRA status |
| `results/history.json` | One row per scored configuration over time |
| `golden/cases.jsonl` (dev, 292 + device), `golden/heldout/heldout.jsonl` (168) | Golden sets. Golden-v2 has 318 dev+device cases and 168 held-out. The device case `d-corr-dinner-1` is in `cases.jsonl` |
| `tools/pipeline_v2.py`, `score_v2.py`, `reguard.py`, `guard.py`, `grammar.py`, `cleanup_prompt.py` | Run and score pipeline configs |
| `tools/judge.py`, `validate_judge.py` | Qwen3-4B judge (77.5% agreement with 40 hand labels, conservative) |
| `tools/phase2_chain5.sh` | 1.5B LoRA → GGUF export → held-out eval, resumable (rerun to continue) |
| `tools/ft/train_lora.py` | CPU LoRA training (`--lowmem`: bf16 frozen base, bs 4, maxlen 448, checkpoint every 25 steps) |
| `tools/ft/export_gguf.sh` | Merge the adapter and quantize to Q4_K_M |
| `work/ft/train3.jsonl` | Fine-tune data v3: 6,000 pairs, including run-on and email-layout generators. Held-out overlap 0 |
| `work/ft/lora3-1.5b/` | LoRA adapter and checkpoints |
| `models/llm/` | GGUFs, including `qwen2.5-1.5b-flowft3-q4_k_m.gguf` (custom 1.5B, 986 MB, sha256 `66132976ce1a9fa1632d8b88360436bd1fa0331534b815109e8a4de58703932c`) and `qwen2.5-0.5b-flowft2-q4_k_m.gguf` (398 MB) |
| `.venv-cohere/` | Python env for training |
| `engines/llama.cpp/cmake-out/` | llama.cpp build (named so it survives a box replacement) |
| `patches/README.md`, `patches/flowcleanup-phase2-rules-and-guard.diff` | Phase-2 app patch. It targeted f0311a9 and **has since been applied** in v4.1 (027cd93) |
| `docs/` | `engines.md`, `llm-integration.md`, `personalization.md`, `phase2-notes.md`, `phase2-results.md` |

**Artifacts `/workspace/dictation-app-artifacts/`:**
- `v4/` has the v4 IPA and `PROGRESS.md`, the app-side progress log. **Read it for the latest app status.**
- `testlab-run1/` and `testlab-v4/` hold the Test Lab exports and `graded.md` scorecards.
- `review-meta-muse-027cd93.md` is the outside code review.
- `sim-test/` has the Simulator test outputs.

---

## 4. How to build and install

**Build the IPA** (no Mac needed):
1. Push to `main` in st-kemp/flow-dictate, or run **Actions → Build IPA → Run workflow**.
   - Steps: newest Xcode → `swift test` for FlowCleanup → `xcodegen generate` → unsigned `xcodebuild archive` → package.
2. Download the **FlowDictate-ipa** artifact. Inside:
   - `FlowDictate.ipa`: ad-hoc signed, **with** the App Group entitlement. **Use this one.**
   - `FlowDictate-unsigned.ipa`: a fallback.
3. Also run **Simulator test**. Since bedbb9b it's a strict gate, so a UI test failure fails the job.
4. Check the runs:
   ```bash
   gh run list -R st-kemp/flow-dictate -L 10
   gh run download <run-id> -R st-kemp/flow-dictate -n FlowDictate-ipa -D /workspace/dictation-app-artifacts/<version>/
   ```
   - **This morning's problem:** jobs on both macos-15 and macos-26 sat queued for about 15 minutes and were then cancelled ("job was not acquired by Runner"). Workflows were moved to macos-26 in 089b3e2. If this happens again, re-run later.

**Copy to Stephen's laptop** (the one in Downloads is `C:\Users\steph\Downloads\FlowDictate-v4.ipa`). Use CopyFromBox with his machine id, or ask the parent to deliver the file.

**Install with Sideloadly (Windows):**
1. Drag the IPA into Sideloadly, enter the Apple ID, and click Start.
2. On the iPhone, enable Developer Mode and trust the developer app.
3. In the app, tap **Download** on the welcome screen to fetch the 1.1 GB Qwen model.
4. Add the Flow keyboard and turn on **Allow Full Access**.
5. Re-sign every 7 days.

**Package unit tests (Linux):**
`swift test --package-path Packages/FlowCleanup`. Swift isn't on PATH on the box right now; it's installed per user and has disappeared after box replacements before.

---

## 5. Current state & version history

| Commit | Version | Contents |
|---|---|---|
| 8155a83 / 9244f5e | v3 | Full transcript across pauses, chunked AI cleanup, QWERTY keyboard, Test Lab, History, auto-insert sessions |
| b0af5e2 | | Fixes from Test Lab run 1: quiet-speech capture, diagnostics, host return |
| 9f415ee, 7bb2834 | | Rules gaps (clause-restart corrections, numbers to digits), OutputGuard |
| 7515e3b … c516978 | v4.0 (4) | Onboard Qwen LLM engine (llama.swift 3.1.1), model download/verify, Whisper mode, Test Lab runs every engine |
| **f0311a9** | **v4.0** | Model warm-up for the state the app will dictate in. **Last IPA Stephen has:** `/workspace/dictation-app-artifacts/v4/FlowDictate.ipa`, 5,495,818 bytes |
| 8407465 | | **Keyboard result hand-off fix:** per-result files, keyboard polling, insert verification, visible Insert button, hand-off log. Rules for "actually maybe Y" and "... instead" corrections (the dinner sentence). Wording guard |
| 027cd93 | v4.1 (5) | Prompt v5, guard v3, rules-v5, sticky per-session LLM backend |
| 335e330 | | Onboard deadline starts after the warm-up load (cold-start timeout) |
| bedbb9b | | Review fixes: overall cleanup budget, visible fallback note, Whisper wait cap, strict Simulator CI gate, no duplicate-prone insert retries |
| ecb5055 | | Chunk joins keep one space (no paragraph break); "no way" (misheard "no wait") is a correction marker |
| 089b3e2 | | CI on macos-26; **allowed-words grammar wired** into the sampler; v4 migration waits for the model download; CI-only hand-off seed + Simulator UI test |
| 6315e6f | | Rules: "maybe we could try X or actually no let's do Y" drops the earlier suggestion (Test Lab long-003 / g057) |
| 63ecbb9 | | "Use basic cleanup now" button |
| eebc096 | | README update |
| d05cb7d | | CI runners switched to macos-15-intel |
| **b35bcc2** | | WIP AI edit freedom library (Strict/Balanced/Loose guard, SoundAlike, word diff). Library only, not wired into app/Settings. Default Strict. Package tests 80/80 pass |

**Uncommitted work in the app repo:**
- `Packages/FlowCleanup/Sources/FlowCleanup/EditFreedom.swift` (untracked)
- `Packages/FlowCleanup/Sources/FlowCleanup/EditFreedomGuard.swift` (untracked)
- `Packages/FlowCleanup/Sources/FlowCleanup/WordDiff.swift` (untracked)

These are v4.2 work in progress. Another agent (the app worker) may be editing them, so **don't overwrite them**.

**v4.2 "everything" build (planned for tonight, ~6 PM CST).** Stephen can't test until tonight, and he said to roll everything in and test on our side. Scope:
- deferred review fixes
- the allowed-words grammar
- the **AI edit freedom** setting (Strict / **Balanced default** / Loose), with History showing what he said next to what the AI changed
- Test Lab fixes
- the **0.5B-for-keyboard** decision (whether to use the smaller model on the CPU keyboard path)
- the **custom 1.5B fine-tune**, if it beats 80.4% on held-out

**Custom 1.5B fine-tune (as of ~9:02 AM CST):**
- Training: data v3, 1,500 steps. It OOM-killed at step 1451 at 8:52 AM CST and resumed from the step-1450 checkpoint.
- Export: `logs/chain5-rerun.log` shows "export" at 08:57 and "eval" at 08:58.
- GGUF: `models/llm/qwen2.5-1.5b-flowft3-q4_k_m.gguf`.
- Held-out eval: config `F-r5-1.5b-ft3`, **400/487 done**. **No score yet.**
- `tools/phase2_chain5.sh` (PID 281809) and a llama-server are still running.
- Compare it with the best, **80.4% (guard v3) / 81.5% (guard v1)**.

---

## 6. Test results

### 6.1 Offline accuracy (golden-v2, held-out 168 cases, match-only PASS)
Source: `/workspace/flowdictate-evals/EVALS.md`, "Phase 2" table (generated Dec 9 00:02 CST).

| Configuration | Held-out PASS | Held-out exact | Dev PASS | Device (speech ok, n=14) |
|---|---|---|---|---|
| rules 7bb2834 (v4 app rules) | 71.4% | 64.9% | 71.9% | 85.7% |
| rules 7bb2834 → 1.5B prompt v4 → guard v1 (v4 app config) | 76.8% | 75.6% | 78.8% | 78.6% |
| rules-v5 only | 73.8% | 67.3% | 74.0% | 85.7% |
| rules-v5 → 1.5B v4 → guard v1 / v3 | 77.4% / 76.8% | | | |
| rules-v5 → 1.5B v5 + grammar → guard v1 | **81.5%** | 79.8% | 78.4% | 85.7% |
| **rules-v5 → 1.5B v5 + grammar → guard v3 (recommended)** | **80.4%** | 78.6% | 78.8% | 85.7% |
| rules-v5 → 0.5B LoRA ft2 → guard v1 / v3 | 76.8% / 76.8% | | | |

- **Guard choice:** guard v1 scores 1 point higher, but it lets 6 meaning changes through on held-out, versus 3 with guard v3. That's why v3 is recommended.
- **Judged (Qwen3-4B judge)** held-out: rules 74.4%, v4 config 78.6%, rules-v5 76.8%. The judge was stopped at 06:18 to prioritize the 1.5B training.
- **Where the best config still fails (33 held-out cases):**
  - 16 punctuation or style-only differences
  - 11 changed, dropped or added words
  - 2 number format, 3 capitalization, 1 layout
  - By category: long run-ons 8, email format 6, self-corrections 5, numbers 5, emails/URLs 2
- **Golden-v1** (older, 292 cases): rules 52.4% exact, best LLM 61.3% exact. These numbers come from a different set and aren't comparable to the held-out PASS above.

### 6.2 Speech engines (box, TTS and LibriSpeech clips; optimistic)
- Cohere Transcribe 2 Nano: about 2.1% WER* on TTS, but it uses about 3.6 GB RAM and has no ready iPhone port.
- whisper.cpp small: about 3.6%.
- Whisper mode in the app is WhisperKit small.en/base.en. It hasn't been compared against Apple Speech on Stephen's voice yet.

### 6.3 Device Test Lab
**testlab-run1 (v3 era):** rules 12/12/2, apple-fm 9/9/8, final 10/9/7 (pass/partial/fail of 26).

**testlab-v4 (Stephen's v4 test, app 4.0 f0311a9)**, from `/workspace/dictation-app-artifacts/testlab-v4/graded.md`:
- **25 recordings.** The AI produced the final text on 23, and 2 fell back to rules.
- Settings: Apple auto-punctuation off, boost quiet speech on, cleanup = onboard-llm, speech = Apple Speech.
- **By engine (pass/partial/fail):**

  | Engine | Pass | Partial | Fail |
  |---|---|---|---|
  | rules | 9 | 14 | 2 |
  | onboard-llm | 9 | 13 | 3 |
  | apple-fm | 10 | 12 | 3 |
  | **final** | **9** | **13** | **3** |

- **Fallbacks:** 1 timeout (fill-001: 10.2 s, 0 tokens, which was the cold-start bug, fixed in 335e330) and 1 dropped_content.
- **Backends:** all Metal, because it was an in-app run. Tokens/s: 44 on Metal.
- **Timings:** mean speech 11.2 s; onboard-llm mean 1.02 s, max 10.22 s; apple-fm mean 1.85 s.
- **Failure causes (final text):**
  - **speech misheard/lost: 12**, the biggest bucket
  - cleanup kept something: 6
  - cleanup dropped something: 6
  - cleanup added something: 3
  - format/layout: 2
- **Weak categories:** corrections, lists, long dictations, punctuation, email.

**Takeaway:** on the device, **speech recognition errors dominate**. That supports Stephen's idea to loosen the word lock so the cleanup can repair likely mishearings (for example "$59" heard as "$859").

### 6.4 Field reports (Dec 9)
- **Keyboard:** recorded in place without bouncing to the app. **Fixed.**
- **Keyboard result:** it was **not inserted** and was **not on the clipboard**. The result was visible in the main app. The fix is in 8407465, **not verified on the device**.
- **Dinner sentence:** corrections were ignored, and "how does 8:30 PM sound" was reworded to "how about 8:30". Stephen's output: "I'm thinking we could go for dinner this Tuesday, actually maybe Wednesday. How about 8:30 PM at the Italian place? Actually, maybe we should go to the German restaurant instead. Does that work for you?"
  - The LLM *did* run. It ignored the corrections, and the guard let the rewording through.
  - Rules in 8407465 now produce the expected text exactly. There's a golden case `d-corr-dinner-1`.
- **Slowness:** probably the keyboard CPU path. Check the Diagnostics timings on the phone.

### 6.5 Outside code review (`/workspace/dictation-app-artifacts/review-meta-muse-027cd93.md`)
| # | Finding | Status |
|---|---|---|
| HIGH 1 | Keyboard cleanup is CPU-only, borderline against its deadline, and silently falls back to rules | Mitigated: overall budget, visible fallback note, "Use basic cleanup now", warm model |
| HIGH 2 | Whisper finish() can hang on a first-time download | Fixed: wait cap (bedbb9b) |
| HIGH 3 | Simulator CI went green when UI tests failed | Fixed: strict gate (bedbb9b) |
| MED 4 | Chunk joins insert a paragraph break every 110–150 words | Fixed: ecb5055 |
| MED 5 | Insert verification can double-insert | Fixed: bedbb9b |
| MED 6 | AllowedWordsGrammar was never used | Fixed: wired in 089b3e2 |
| MED 7 | Silent v4 migration | Fixed: 089b3e2 |
| MED 8 | Idle sessions keep the mic on | Not confirmed fixed |
| LOW 9 | README/docs drift | Updated (eebc096) |
| LOW 10 | Small rules nits | Some fixed |

The review's suggestion to make Apple FM the default was withdrawn, because Qwen did better in Stephen's Test Lab.

---

## 7. Known issues & unverified items

1. **Keyboard result hand-off (8407465)** hasn't been tested on the phone. Unknown: whether the App Group works under free signing. Read the Diagnostics "Last result hand-off" section and the keyboard event log from Stephen's next test.
2. **Keyboard CPU-only inference** is slow, and there's a risk of silent fallback on long dictations. The fallback is now visible, but the real phone timing is unknown.
3. **Speech mishearings** are the largest device failure source (12 of the v4 Test Lab causes).
4. **Auto-return to the host app** uses private APIs and is unverified.
5. **Corrections and rewording.** The rules and guard fixes for "actually maybe/instead" are in code, but Stephen hasn't seen them on the device.
6. **No v4.1/v4.2 IPA yet.** The GitHub macOS runner capacity problem this morning.
7. **The custom 1.5B fine-tune hasn't been scored yet.**
8. **The box can be replaced** without warning. Lost before:
   - folders named dist/build/out
   - virtualenvs
   - one uncommitted change
   Keep durable work in other folders and commit locally.
9. **Hosting a custom GGUF for the phone to download** (a Hugging Face repo) would be public and needs Stephen's OK. The in-app download and import from Files is the alternative.

---

## 8. Accuracy plan (DAB-8; approved 5 steps)

Goal: **95% PASS on golden-v2 held-out** (stretch). Targets: **about 85% for tonight's build, about 90% within a week.**

1. **Error analysis.**
   - Categorize the 33 remaining held-out failures of the best config, and the device Test Lab failures.
   - Split "speech engine misheard" from "cleanup got it wrong".
   - Biggest buckets: run-ons, email layout, self-corrections, numbers.
2. **Better metrics plus a held-out split.**
   - golden-v2 = dev 292 + held-out 168 + device 26+.
   - Report match-only PASS, exact, and judged PASS.
   - Validate the judge on hand labels.
   - Never tune on held-out.
3. **Synthetic data and LoRA fine-tunes.**
   - 0.5B ft2: 76.8%, didn't make the cut.
   - 1.5B ft3 on data v3 (6,000 pairs, with run-on and email generators): **scoring in progress**.
   - Next: a second round on whatever still fails.
4. **Prompt and guard work.**
   - Prompt v5 beats v4.
   - Guard v3 cuts meaning changes.
   - Wording guard: correction residue, question openers, lost "?".
   - Rules now pre-resolve "actually maybe/instead".
   - **New:** AI edit freedom levels.
     - **Strict:** grammar plus guard v3.
     - **Balanced (default):** sound-alike substitutions only, 15% cap on changed words, correction residue still blocked.
     - **Loose:** only big meaning changes blocked.
     - Score Strict against Balanced on held-out first. If Balanced is clearly worse, keep Strict as the default and tell Stephen.
5. **Personalization.**
   - Custom vocabulary (`vocabulary.json`, spoken→written mappings).
   - Learn from Stephen's History edits, and export them as eval cases and training pairs.
   - Design: `/workspace/flowdictate-evals/docs/personalization.md`.

**Other models:**
- **Cleanup:** a 3B model is more accurate but slower and riskier on memory in the keyboard. Only test it if the custom 1.5B stalls below about 88%. If keyboard timing is bad, use 0.5B in keyboard mode and 1.5B in the app.
- **Speech:** compare WhisperKit with Apple Speech on recorded clips. Look at Cohere Transcribe 2 Nano later; it has no iPhone port.
- **Quantization note:** the "1.1 GB" is **quantization** (about 4-bit), not distillation. Stephen asked about this.

---

## 9. Next steps checklist

- [ ] **Finish the 1.5B ft3 eval.** When `logs/chain5-rerun.log` shows `chain5-done`, score it with `tools/score_v2.py` and `reguard.py` (guard v1 and v3), and compare with 80.4% / 81.5%. Add rows to `results/history.json` and `EVALS.md`. Include it in v4.2 only if it beats the best.
- [ ] **v4.2 build:**
  - [ ] Commit the EditFreedom/WordDiff work (coordinate with the app worker).
  - [ ] Wire the edit-freedom setting into Settings, the guard and History.
  - [ ] Finish the deferred review items, including the idle-mic battery item.
  - [ ] Test Lab fixes.
  - [ ] Decide on 0.5B for the keyboard.
  - [ ] Bump the version to 4.2.
- [ ] **Test on our side:**
  - `swift test --package-path Packages/FlowCleanup`
  - held-out eval of the app's exact rules/prompt/guard
  - GitHub Actions Build IPA and Simulator test (strict gate)
- [ ] **Deliver the IPA** before about 6 PM CST (copy it to Stephen's laptop Downloads).
- [ ] **Stephen's tonight test:**
  - keyboard dictation in another app, several times in a row → does it insert?
  - the dinner sentence
  - whispered speech and Whisper mode
  - Test Lab export + Diagnostics report (hand-off log, timings, fallback notes)
- [ ] **Grade** his Test Lab export with `tools/grade_testlab.py`, convert with `tools/testlab_to_eval.py`, and add the failure cases to the golden set.
- [ ] **Accuracy:** second fine-tune round, personalization design → implementation.
- [ ] **Rules to respect:**
  - pushes only to st-kemp/flow-dictate (Stephen approved pushing there and ongoing work)
  - no new accounts (a Kaggle/Colab GPU needs his OK)
  - no money
  - no contacting anyone

---

## 10. Commands cheat sheet

```bash
# App repo
cd /workspace/dictation-app
git log --oneline -15
git status --short
swift test --package-path Packages/FlowCleanup

# CI
gh run list -R st-kemp/flow-dictate -L 10
gh run download <id> -R st-kemp/flow-dictate -n FlowDictate-ipa -D /workspace/dictation-app-artifacts/v4.2/

# Grade a Test Lab export from the phone
cd /workspace/dictation-app
python3 tools/grade_testlab.py <export.json> --out /workspace/dictation-app-artifacts/<run>/
python3 tools/testlab_to_eval.py <export.json> --out <cases.jsonl>

# Evals
cd /workspace/flowdictate-evals
tail -50 PROGRESS.md; tail -40 EVALS.md
# 1.5B LoRA chain (resumable; skips finished steps)
setsid nohup tools/phase2_chain5.sh > logs/chain5-rerun.log 2>&1 &
tail -5 logs/chain5-rerun.log
# Re-apply a guard version to existing outputs, then score
python3 tools/reguard.py work/<outputs>.jsonl v3
python3 tools/score_v2.py ...        # see --help
# Check memory before starting a model job (run ONE model job at a time)
free -g; ps aux --sort=-rss | head
```

**Key paths recap:**
- App: `/workspace/dictation-app`
- Evals: `/workspace/flowdictate-evals`
- Artifacts: `/workspace/dictation-app-artifacts` (v4 IPA in `v4/`, Test Lab v4 scorecard in `testlab-v4/graded.md`, review in `review-meta-muse-027cd93.md`)
- This file: `/workspace/dictation-app/HANDOFF.md` and `/workspace/dictation-app-artifacts/HANDOFF.md`
