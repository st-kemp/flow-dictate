import Foundation

/// Values injected from Config/Shared.xcconfig through each target's Info.plist.
/// Change identifiers in Config/Shared.xcconfig, not here.
enum AppConfig {
    static let appGroupID = info("FDAppGroupID") ?? "group.com.stephenkemp.flowdictate"
    static let urlScheme = info("FDURLScheme") ?? "flowdictate"

    private static func info(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }
}
