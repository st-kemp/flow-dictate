/// Which llama.cpp backend the onboard model should run on, decided once per situation so the model is loaded once per
/// session and stays warm (a switch means reloading the model and re-decoding the ~1,300-token prompt prefix).
///
/// iOS forbids GPU (Metal) work from a background app, and keyboard dictation always runs with the app in the
/// background. So:
/// - a session started from the keyboard uses the CPU for its whole life, even while the app is briefly on screen;
/// - a session started inside the app uses Metal while the app is on screen and the CPU once it is in the background.
public enum LLMBackendPolicy {
    public static func useGPU(appActive: Bool, keyboardSession: Bool) -> Bool {
        appActive && !keyboardSession
    }
}
