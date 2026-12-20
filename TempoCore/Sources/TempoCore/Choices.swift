import Foundation

/// The wording and the option lists for settings that appear in more than one place.
public enum Choices {
    /// Name, then the two-letter code the player understands.
    public static let languages: [(name: String, code: String)] = [
        ("Albanian", "sq"), ("Arabic", "ar"), ("Bulgarian", "bg"), ("Chinese", "zh"), ("Croatian", "hr"),
        ("Czech", "cs"), ("Danish", "da"), ("Dutch", "nl"), ("English", "en"), ("Finnish", "fi"),
        ("French", "fr"), ("German", "de"), ("Greek", "el"), ("Hebrew", "he"), ("Hindi", "hi"),
        ("Hungarian", "hu"), ("Italian", "it"), ("Japanese", "ja"), ("Korean", "ko"), ("Norwegian", "no"),
        ("Persian", "fa"), ("Polish", "pl"), ("Portuguese", "pt"), ("Romanian", "ro"), ("Russian", "ru"),
        ("Serbian", "sr"), ("Spanish", "es"), ("Swedish", "sv"), ("Turkish", "tr"), ("Ukrainian", "uk"),
        ("Urdu", "ur"),
    ]

    public static func language(_ code: String, none: String) -> String {
        languages.first { $0.code == code }?.name ?? none
    }

    public static let refreshHours: [(hours: Int, label: String)] = [
        (6, "6 hours"), (12, "12 hours"), (24, "1 day"), (72, "3 days"), (168, "1 week"),
    ]

    public static func refresh(_ hours: Int) -> String {
        refreshHours.first { $0.hours == hours }?.label ?? "\(hours) hours"
    }

    public static let cacheDays: [(days: Int, label: String)] = [
        (0, "Never"), (1, "Every day"), (3, "Every 3 days"), (7, "Every week"), (30, "Every month"),
    ]

    public static func cacheDays(_ days: Int) -> String {
        cacheDays.first { $0.days == days }?.label ?? "Every \(days) days"
    }

    public static let cacheMb: [(mb: Int, label: String)] = [
        (0, "No limit"), (25, "25 MB"), (50, "50 MB"), (100, "100 MB"), (250, "250 MB"),
    ]

    public static func cacheLimit(_ mb: Int) -> String {
        cacheMb.first { $0.mb == mb }?.label ?? "\(mb) MB"
    }

    public static func buffer(_ value: Int) -> String {
        switch value {
        case Repo.bufferSmall: return "Small"
        case Repo.bufferLarge: return "Large"
        default: return "Normal"
        }
    }

    /// Milliseconds of stream held before it is shown, for each buffer setting.
    public static func bufferMs(_ value: Int, live: Bool) -> Int {
        switch value {
        case Repo.bufferSmall: return live ? 600 : 1000
        case Repo.bufferLarge: return live ? 5000 : 8000
        default: return live ? 1500 : 3000
        }
    }

    public static func picture(_ value: Int) -> String {
        switch value {
        case Repo.pictureStretch: return "Stretch"
        case Repo.pictureZoom: return "Zoom"
        default: return "Fit"
        }
    }

    public static let sortNames = ["Provider order", "A to Z", "Z to A", "Newest first"]

    /// Player names that providers commonly accept.
    public static let userAgents: [(name: String, value: String)] = [
        ("Standard", XtreamApi.defaultUserAgent),
        ("Tempo Player", "TempoPlayer"),
        ("VLC", "VLC/3.0.21 LibVLC/3.0.21"),
    ]

    public static func userAgent(_ value: String) -> String {
        userAgents.first { $0.value == value }?.name ?? "Custom"
    }

    /// "1,234 channels", "1 channel".
    public static func count(_ n: Int, _ one: String, _ many: String) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return (f.string(from: NSNumber(value: n)) ?? String(n)) + " " + (n == 1 ? one : many)
    }

    /// "Empty", "340 KB" or "12.4 MB".
    public static func megabytes(_ bytes: Int64) -> String {
        if bytes < 100_000 { return "Empty" }
        if bytes < 1_000_000 { return "\(bytes / 1000) KB" }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    /// "1:02:03" or "2:03" for a position in milliseconds.
    public static func duration(_ ms: Int64) -> String {
        let total = max(ms, 0) / 1000
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The first letters of the first two words, for a channel without a logo.
    public static func initials(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }.prefix(2)
        return words.compactMap { $0.first }.map { String($0).uppercased() }.joined()
    }
}
