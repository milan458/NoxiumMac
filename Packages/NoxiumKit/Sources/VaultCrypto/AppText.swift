import Foundation

/// Text the packages show to people, looked up in the app's own String Catalog and in the
/// language picked on the lock screen. The keys live in App/Localizable.xcstrings (added by
/// hand: Xcode doesn't extract strings from package sources into the app's catalog).
public enum AppText {
    public static func string(_ value: String.LocalizationValue) -> String {
        var resource = LocalizedStringResource(value, bundle: .main)
        if let id = UserDefaults.standard.string(forKey: "appLanguage") { resource.locale = Locale(identifier: id) }
        return String(localized: resource)
    }
}
