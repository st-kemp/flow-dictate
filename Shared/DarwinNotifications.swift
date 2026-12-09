import Foundation

/// Cross-process signals between app and keyboard (carry no data; data goes through the App Group).
enum DarwinName {
    static let startRequested = AppConfig.appGroupID + ".start"
    static let stopRequested = AppConfig.appGroupID + ".stop"
    static let endSessionRequested = AppConfig.appGroupID + ".endsession"
    static let dictationFinished = AppConfig.appGroupID + ".finished"
    static let stateChanged = AppConfig.appGroupID + ".state"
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
