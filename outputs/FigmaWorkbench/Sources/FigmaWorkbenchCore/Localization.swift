import Foundation

public enum FigmanLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, zh, en
    public var id: String { rawValue }
    public var title: String { switch self { case .system: return L10n.tr("跟随系统", "System"); case .zh: return "简体中文"; case .en: return "English" } }
}

/// The stored preference is presentation-only. It never translates source design text,
/// user prompts, IDs, protocol fields, or stored workflow state.
public enum L10n {
    public static var language: FigmanLanguage {
        get {
            if let override = ProcessInfo.processInfo.environment["FIGMAN_LANGUAGE"], let language = FigmanLanguage(rawValue: override) { return language }
            return FigmanLanguage(rawValue: UserDefaults.standard.string(forKey: "figman.language") ?? "system") ?? .system
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "figman.language") }
    }
    public static var isEnglish: Bool {
        language == .en || (language == .system && !(Locale.preferredLanguages.first ?? "en").hasPrefix("zh"))
    }
    public static var locale: Locale { Locale(identifier: isEnglish ? "en" : "zh-Hans") }
    public static func tr(_ zh: String, _ en: String) -> String { isEnglish ? en : zh }
    /// Presentation only: honor the selected app language while retaining the user's time zone.
    public static func date(_ value: Date, date: Date.FormatStyle.DateStyle = .abbreviated,
                            time: Date.FormatStyle.TimeStyle = .shortened) -> String {
        value.formatted(Date.FormatStyle(date: date, time: time).locale(locale))
    }
}
