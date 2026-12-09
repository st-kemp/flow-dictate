# Engines, quiet speech and returning to the host app

## Plug-in points

- **Speech**: `SpeechEngine` (App/SpeechEngine.swift). Apple Speech is `AppleSpeechEngine`. A new engine (for example an on-device Whisper
  model) implements begin / feed(buffer) / finish / cancel, is added to `SpeechEngines.infos` and `make(id:)`, and shows up in
  Settings › Speech engine. The microphone engine, session and gain stay in `DictationController`, so engines only see buffers.
- **Cleanup**: `CleanupEngine` (App/CleanupEngine.swift). Rules and Apple Intelligence exist. An onboard LLM implements
  `clean(_ request:) async -> EngineRun` and is added to `CleanupEngines.all`; Settings › Cleanup engine picks it. Output goes through
  `PostPolish` (closing period, paragraphs, trailing-space and question-mark fixes) and the validator like the other engines. Test Lab
  exports record every engine's output under its id.

## v4: onboard cleanup model (default)

- `OnboardLLMEngine` ("onboard-llm", App/OnboardLLMEngine.swift) is the default cleanup engine; v4 switches existing installs to it once
  (`CleanupEngines.migrateToV4`). Apple Intelligence and Rules stay selectable.
- Pipeline (the eval's "hybrid + guard"): rules (TextCleaner), then Qwen2.5 with prompt v4 (FlowCleanup `LLMPromptV4`, generated from the
  evals' tools/cleanup_prompt.py by tools/gen_prompt.py) fed the rules output, chunked at ~110-150 words, then `OutputGuard.check(raw, llm, rules)`
  and `PolishValidator.correctionResidue`, per-chunk fallback to the rules text, then `PostPolish`.
- Runtime (`LlamaRunner`, App/LlamaRunner.swift): llama.cpp via mattt/llama.swift 3.1.1 (exact), main app only. n_ctx 3072 (v4.1), n_batch 512,
  greedy, no repetition penalty, stop at <|im_end|> or min(1500, words x 2.5 + 80) tokens, deadline 8 s per chunk on Metal / 15 s on CPU.
  Metal (all layers) for in-app sessions while the app is on screen, CPU (n_gpu_layers 0, no KQV / op offload) otherwise; switching reloads the model.
  v4.1: a session started from the keyboard stays on the CPU for its whole life (LLMBackendPolicy), so the model loads once per session on the backend it dictates on and is kept warm (with its cached prompt prefix) until the session ends. Prompt v5 (n_ctx 3072) and guard v3 are used; rules-v5 adds spoken quotes/punctuation words and repeats.
  The prompt prefix (system + few-shot turns, ~990 tokens) is decoded once per load and kept in the KV cache; each dictation does
  `llama_memory_seq_rm` from the prefix and decodes only its own turn. Loaded when a session starts, unloaded on memory warnings
  and when the session ends.
- Model files (App/ModelStore.swift): Qwen2.5 1.5B Q4_K_M (1.12 GB, default) or 0.5B (491 MB, fast) from Hugging Face, in
  Application Support/Models (excluded from backup), resumable (resume data kept), Wi-Fi only unless "Allow cellular data", SHA-256
  verified before use, or imported from Files (.gguf, matched by size and verified). Until verified, the engine is unavailable and the
  rules are used.
- Simulator: llama.swift has no Simulator slice, so the Simulator workflow drops it (tools/strip_device_only.py) and the engine
  reports "not in this build".

## v4: Whisper mode (speech)

`WhisperSpeechEngine` (App/WhisperSpeechEngine.swift), WhisperKit 1.1.1: "Whisper mode (small.en)" (openai_whisper-small.en_217MB)
or "Whisper mode fast (base.en)". Audio is collected as 16 kHz mono while recording and transcribed once after stop (language en,
temperature 0, no timestamps, VAD chunking for long audio) after an energy VAD gate (no speech, no Whisper call) and RMS
normalization to about -20 dBFS. Neural Engine + CPU only (no GPU, so it works in the background). Apple Speech runs alongside for the
live preview and is the fallback while the model downloads (first use) or if Whisper fails or returns a typical silence hallucination.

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
