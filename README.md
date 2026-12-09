# Flow Dictate

A free, personal smart-dictation app for iPhone that works better than the built-in phone dictation: a custom keyboard with a mic button, live Apple speech recognition, and cleanup that removes fillers and stutters, applies spoken corrections ("no wait", "scratch that"), and formats paragraphs and lists. On iOS 26 with Apple Intelligence the on-device model does the cleanup; bounded rule-based cleanup is the fallback everywhere else.

Built without a Mac: the Xcode project is generated and compiled on free GitHub Actions macOS runners, and the IPA is sideloaded from Windows with Sideloadly.

## Architecture

```
App/                      SwiftUI containing app "Flow Dictate" (iOS 17+)
  DictationController     AVAudioSession + AVAudioEngine + SFSpeechRecognizer (on-device when supported),
                          live text, auto-restarts recognition segments, keeps running in background
  TextPipeline            raw transcript -> rules -> on-device model (default: Qwen2.5 1.5B via llama.cpp, OnboardLLMEngine; Apple Foundation Models optional) -> guard -> fallback to rules
  LLMPolisher             Apple Foundation Models (#if canImport + #available(iOS 26)), guided generation,
                          8-25 s timeout, output validated (no new facts, no chat replies), else rules
  CleanupLabView          "Test cleanup" screen: raw vs rules vs Apple Intelligence
Keyboard/                 Custom keyboard extension (UIKit): Dictate/Stop, Insert last, globe, space, delete, return
Shared/                   Compiled into both targets
  AppConfig               reads App Group id + URL scheme from Info.plist
  HandoffStore            App Group UserDefaults: last text + timestamp + id, recording heartbeat
  DarwinNotifications     cross-process "stop" / "finished" / "state changed" signals
Packages/FlowCleanup/     Pure Swift package (no Foundation/UIKit), unit-tested with `swift test`
  TextCleaner             spoken punctuation, addresses, list commands -> fillers -> bounded self-corrections
                          -> stutters -> formatting (weekday/month caps, questions, list lines)
  Polish                  LLM prompt + output validator
Config/                   Shared.xcconfig (ALL identifiers), Info.plists, entitlements
project.yml               XcodeGen spec (the .xcodeproj is generated on CI, not committed)
.github/workflows/build.yml
```

**Flow:** in any app, switch to the Flow keyboard and tap **Dictate**. Keyboards can't use the microphone, so the keyboard opens `flowdictate://dictate` (responder-chain trick used by third-party keyboards). The app starts listening immediately and shows live text. Because the audio session stays active in the background (`UIBackgroundModes: audio`), you can swipe back to your app while it keeps listening; the keyboard's button turns into **Stop & insert**. Stopping (from the keyboard or the app) runs the cleanup, saves the text to the App Group **and** the clipboard, and the keyboard inserts it once (fresh within 3 minutes, never twice). **Insert last** re-inserts the last dictation, or the clipboard if the App Group isn't working.

iOS has no public API to jump back to the previous app. After stopping in the app, tap the **◀ App name** link at the top-left of the status bar (or swipe right along the bottom edge).

**Changing identifiers:** edit only `Config/Shared.xcconfig` (`BUNDLE_ID_BASE`; the keyboard is `BUNDLE_ID_BASE.keyboard`, the App Group is `group.BUNDLE_ID_BASE`, plus `URL_SCHEME`).

## Building with GitHub Actions (free)

1. Create a free GitHub account and a new **private** repository (e.g. `flow-dictate`). Private repos get 2,000 free Actions minutes/month; macOS minutes count 10x, so that's about 200 macOS minutes, roughly 15-20 builds. A **public** repo has unlimited free minutes.
2. Push this folder:
   ```
   git remote add origin https://github.com/<you>/flow-dictate.git
   git branch -M main
   git push -u origin main
   ```
3. Every push to `main` (or **Actions → Build IPA → Run workflow**) runs: select newest Xcode, `swift test` for the cleanup package, `brew install xcodegen`, `xcodegen generate`, unsigned `xcodebuild archive`, then packages the IPA.
4. Open the finished run and download the **FlowDictate-ipa** artifact (a zip). Inside:
   - `FlowDictate.ipa`: ad-hoc signed carrying the App Group entitlement. **Use this one.**
   - `FlowDictate-unsigned.ipa`: no signature at all, a fallback if Sideloadly complains about the first.

## Installing from Windows with Sideloadly

1. Install **iTunes** and **iCloud** from Apple's website (the non-Microsoft-Store versions Sideloadly asks for), then install **Sideloadly** from sideloadly.io.
2. Plug in the iPhone by USB, unlock it and tap **Trust This Computer**.
3. In Sideloadly, drag in `FlowDictate.ipa`, enter your Apple ID (a free one works; consider a secondary Apple ID), and click **Start**. Enter the 2FA code if asked.
4. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode** (iOS restarts), then confirm.
5. **Settings → General → VPN & Device Management** → tap your Apple ID under Developer App → **Trust**.
6. Open Flow Dictate and allow Microphone and Speech Recognition.
7. **Free Apple ID apps expire after 7 days.** Re-sign by running Sideloadly again with the same IPA and Apple ID (your settings are kept). Sideloadly can auto-refresh over Wi-Fi if you leave it running on the PC.

## Enabling the keyboard

1. **Settings → General → Keyboard → Keyboards → Add New Keyboard… → Flow**.
2. Tap **Flow → Allow Full Access** (on). Full Access is needed for the clipboard fallback (`RequestsOpenAccess = true` in the keyboard's Info.plist) and, on some iOS versions, for reading the shared App Group. The keyboard has no network code.
3. In any text field, tap/hold 🌐 and pick **Flow**.

## Known limitations

- **App Groups with free signing:** free-account re-signing may not provision `group.com.stephenkemp.flowdictate`. If so, the keyboard can't see the App Group: auto-insert and the keyboard's Stop button won't work. Dictate still opens the app; stop there, swipe back, and tap **Insert last** (reads the clipboard, needs Full Access) or just paste. The CI's ad-hoc-signed IPA carries the entitlement to give Sideloadly the best chance.
- **Free account limits:** at most **3 sideloaded apps** installed at once and **10 App IDs per 7 days**. This app uses **2 App IDs** (app + keyboard extension), and each re-install with a changed bundle id uses more.
- Keyboard-to-app needs a visible app switch: iOS doesn't allow recording from a keyboard, and there's no API to return automatically.
- Speech recognition: on-device when the phone supports it (no time limit). Server recognition has roughly a 1-minute-per-request limit; the app restarts segments automatically but may drop a word at the boundaries. Recognition in the background relies on the active audio session and is not guaranteed by Apple.
- Rule-based cleanup is a deliberately conservative safety net: a correction removes at most the corrected value, the last few words or one clause, never a greeting or the whole message, and "sorry" / "I mean" / "make that" without pauses only apply when the corrected value lines up (for example "friday sorry thursday"). Spoken list commands: "bullet point" / "new bullet" and "number one, number two..."; "new paragraph" and "new line". Paragraphing of long run-on speech is left to the model.
- The default model pass is Qwen2.5 1.5B run on the phone with llama.cpp (about 1.1 GB download; works on any recent iPhone). Apple Intelligence (Apple Foundation Models) is an optional alternative that needs iOS 26 on an iPhone 15 Pro or newer. Either is skipped, and the rules text used, when unavailable. Its output is rejected (rules are used) if it is empty, reads like a chat reply, adds numbers or several words that weren't said, or drops far more than a spoken correction explains. Use **Test cleanup** in the app to compare raw, rules and model output.
- English (en-US) only in v1. No app icon yet.

## Roadmap

- WhisperKit (on-device Whisper via Core ML) is shipped as an optional speech engine; compare accuracy, latency and battery vs Apple Speech; pluggable `Transcriber` protocol.
- Better LLM cleanup: user dictionary / names, per-app tone (email vs chat), optional user-supplied API key.
- Personal vocabulary (`contextualStrings`), more languages, app icon, haptics, history list.
- Keyboard: QWERTY layout, waveform while listening (done).

## Development

- Simulator beta test: `.github/workflows/simulator-test.yml` builds for the newest iPhone simulator, takes screenshots (app, dictation attempt, Flow keyboard), and runs an in-app speech self-test on clips made with macOS `say` (app launched with `FD_SELFTEST=1`). Download the `simulator-test` artifact from the run.

- Cleanup tests: `swift test --package-path Packages/FlowCleanup` (runs on macOS or Linux).
- Generate the project on a Mac: `brew install xcodegen && xcodegen generate && open FlowDictate.xcodeproj`.
