# Engines, quiet speech and returning to the host app

## Plug-in points

- **Speech**: `SpeechEngine` (App/SpeechEngine.swift). Apple Speech is `AppleSpeechEngine`. A new engine (for example an on-device Whisper
  model) implements begin / feed(buffer) / finish / cancel, is added to `SpeechEngines.infos` and `make(id:)`, and shows up in
  Settings › Speech engine. The microphone engine, session and gain stay in `DictationController`, so engines only see buffers.
- **Cleanup**: `CleanupEngine` (App/CleanupEngine.swift). Rules and Apple Intelligence exist. An onboard LLM implements
  `clean(_ request:) async -> EngineRun` and is added to `CleanupEngines.all`; Settings › Cleanup engine picks it. Output goes through
  `PostPolish` (closing period, paragraphs, trailing-space and question-mark fixes) and the validator like the other engines. Test Lab
  exports record every engine's output under its id.

## Quiet speech

Two layers, both on by default except voice processing:
1. **Software gain** (FlowCleanup `GainNormalizer`): RMS-based adaptive gain up to x20 with a noise gate and a soft limiter, applied to every
   buffer before it goes to the recognizer. Setting: "Boost quiet speech".
2. **Audio mode**: with the boost on the session uses `.record` + `.default` mode (the system may lift soft speech too);
   off, `.measurement` (no system processing). "Voice processing (experimental)" switches to `.playAndRecord` + `.voiceChat` with
   `setVoiceProcessingEnabled(true)` and AGC, and falls back to the plain input if the engine won't start. Not verified on-device whether voice
   processing keeps running in the background session; that is why it is off by default.

## Returning to the app you were typing in

Flow: keyboard opens `flowdictate://dictate?from=keyboard&host=<id>` → app starts the session and recording → shows the small
"Recording started — returning…" screen → tries to switch back.

What happens, in order (`App/HostReturn.swift`), each step runtime-guarded:
1. Which app? The keyboard tries `_hostBundleID` on its parent controller (gone on iOS 26.4+). Otherwise the app watches UIKit's
   `_UIRemoteKeyboards.currentState.sourceBundleIdentifier` via KVO from launch (the approach other open-source dictation keyboards use).
2. Switch: private `LSApplicationWorkspace openApplicationWithBundleID:`; if refused, the host's URL scheme from a small table
   (Messages, Notes, Mail, WhatsApp, Slack, Telegram, ...); otherwise the screen says to swipe back.

**Expected to work vs unverified**: the dictation session itself, ping/pong detection and the settings don't depend on private APIs. The host
detection and the switch-back use private APIs that Apple has been closing; they may do nothing on iOS 27, in which case the swipe-back screen shows.
Diagnostics › "Last auto-return" shows exactly which step worked, so one real test on the phone settles it.
