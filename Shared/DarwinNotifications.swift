import Foundation

/// Cross-process signals between app and keyboard. They carry no data; data goes through the App Group or the
/// clipboard. State and style are encoded in the names themselves so they still work when there is no App Group.
enum DarwinName {
    private static let prefix = "com.stephenkemp.flowdictate."  // fixed: must match in both processes whatever the signing does

    static let startRequested = prefix + "start"
    static let stopRequested = prefix + "stop"
    static let endSessionRequested = prefix + "endsession"
    static let dictationFinished = prefix + "finished"
    static let stateChanged = prefix + "state"
    static let ping = prefix + "ping"
    static let pongReady = prefix + "pong.ready"
    static let pongRecording = prefix + "pong.recording"
    static let pongProcessing = prefix + "pong.processing"
    /// Diagnostics: app asks the keyboard to answer.
    static let keyboardPing = prefix + "kbping"
    static let keyboardPong = prefix + "kbpong"

    static func style(_ raw: String) -> String { prefix + "style." + raw }
}

enum DarwinNotifier {
    static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil, nil, true
        )
    }
}

/// Observes a Darwin notification and calls handler on the main queue while this object is alive.
final class DarwinObserver {
    private let name: String
    private let handler: () -> Void

    init(name: String, handler: @escaping () -> Void) {
        self.name = name
        self.handler = handler
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let me = Unmanaged<DarwinObserver>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { me.handler() }
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(name as CFString),
            nil
        )
    }
}
