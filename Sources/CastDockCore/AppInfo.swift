import Foundation

public enum AppInfo {
    public static let fallbackName = "CastDock"
    public static let displayFallbackName = "CastDock"
    public static let bundleIdentifier = "com.castdock.app"
    public static let version = "0.1.0"

    public static var bundle: Bundle { .main }

    public static var name: String {
        bundle.object(forInfoDictionaryKey: kCFBundleNameKey as String) as? String ?? fallbackName
    }

    public static var displayName: String {
        bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? displayFallbackName
    }
}
