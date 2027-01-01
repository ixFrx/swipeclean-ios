import Combine
import Foundation
import os
import SwiftUI

// MARK: - Supported App Languages

/// Instant live in-app language selection (zero `.xcstrings` bundle swizzling or app restart required).
enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case english = "en"
    case arabic = "ar"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .arabic: return "العربية"
        }
    }

    /// Label shown on the compact 1-tap Home toolbar pill to switch to the *other* language.
    var quickSwitchPillLabel: String {
        switch self {
        case .english: return "ع"
        case .arabic: return "EN"
        }
    }

    var quickSwitchAccessibilityLabel: String {
        switch self {
        case .english: return "التبديل إلى العربية"
        case .arabic: return "Switch to English"
        }
    }

    var layoutDirection: LayoutDirection {
        switch self {
        case .english: return .leftToRight
        case .arabic: return .rightToLeft
        }
    }

    var locale: Locale {
        switch self {
        case .english: return Locale(identifier: "en_US")
        case .arabic: return Locale(identifier: "ar")
        }
    }

    var isRTL: Bool {
        self == .arabic
    }

    var toggled: AppLanguage {
        self == .english ? .arabic : .english
    }
}

extension Notification.Name {
    static let appLanguageDidChange = Notification.Name("swipeclean_appLanguageDidChange")
}

// MARK: - Live Observable Language Manager

/// Pure-Swift singleton & `ObservableObject` driving instant live English ↔ Arabic + LTR ↔ RTL switching
/// across every screen, sheet, alert, radar, compression service, and local notification.
@MainActor
final class AppLanguageManager: ObservableObject {
    static let userDefaultsKey = "swipeclean_appLanguage"
    static let shared = AppLanguageManager()

    /// Thread-safe mirror so non-MainActor services (`BatchNotificationManager`, `CompressionPlanner`,
    /// `ChunkedBatchEngine`, `BucketSegregator`, `ByteSizeFormatter`, etc.) read the live language
    /// without actor hops or `UserDefaults` I/O on every draw call.
    private nonisolated static let cachedLanguageLock = OSAllocatedUnfairLock<AppLanguage>(
        initialState: {
            if let raw = UserDefaults.standard.string(forKey: "swipeclean_appLanguage"),
               let parsed = AppLanguage(rawValue: raw)
            {
                return parsed
            }
            return .english
        }()
    )

    @Published var language: AppLanguage {
        didSet {
            guard oldValue != language else { return }
            UserDefaults.standard.set(language.rawValue, forKey: Self.userDefaultsKey)
            let currentLanguage = language
            Self.cachedLanguageLock.withLock { $0 = currentLanguage }
            BatchNotificationManager.shared.refreshLocalizedCategories()
            NotificationCenter.default.post(name: .appLanguageDidChange, object: language)
        }
    }

    private init() {
        let initial: AppLanguage
        if let raw = UserDefaults.standard.string(forKey: Self.userDefaultsKey),
           let parsed = AppLanguage(rawValue: raw)
        {
            initial = parsed
        } else {
            initial = .english
        }
        self.language = initial
        Self.cachedLanguageLock.withLock { $0 = initial }
    }

    /// Thread-safe live language lookup callable from any actor or detached task.
    nonisolated static var currentLanguage: AppLanguage {
        cachedLanguageLock.withLock { $0 }
    }

    func setLanguage(_ newLanguage: AppLanguage) {
        guard language != newLanguage else { return }
        HapticsManager.shared.buttonTap()
        language = newLanguage
    }

    func toggleLanguage() {
        setLanguage(language.toggled)
    }
}

// MARK: - SwiftUI Environment & Sheet Propagation Helper

struct AppLanguageEnvironmentModifier: ViewModifier {
    @ObservedObject var languageManager: AppLanguageManager

    func body(content: Content) -> some View {
        content
            .environmentObject(languageManager)
            .environment(\.layoutDirection, languageManager.language.layoutDirection)
            .environment(\.locale, languageManager.language.locale)
    }
}

extension View {
    /// Injects `AppLanguageManager`, `layoutDirection`, and `locale` into the view hierarchy.
    /// Apply at app root AND inside every `.sheet` / `.fullScreenCover` so language and RTL direction
    /// update instantaneously everywhere — even while sheets are already open.
    @MainActor
    func applyAppLanguage(_ manager: AppLanguageManager? = nil) -> some View {
        modifier(AppLanguageEnvironmentModifier(languageManager: manager ?? .shared))
    }
}

private final class LockedFormatterBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: T

    init(_ formatter: T) {
        self.formatter = formatter
    }

    func withFormatter<R>(_ body: (T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(formatter)
    }
}

// MARK: - Pure-Swift Lookup & Formatting Engine (`L10n`)

/// Thread-safe pure-Swift localization engine with Western-digit (`0–9`) enforcement,
/// Unicode Left-to-Right Isolation (`\u{2066}...\u{2069}`) for size arrows & technical tokens,
/// natural Saudi/Arab modern iOS phrasing, and grammatical Arabic count helpers.
enum L10n {
    nonisolated static var current: AppLanguage {
        AppLanguageManager.currentLanguage
    }

    nonisolated static var isArabic: Bool {
        current == .arabic
    }

    /// Translates a static English UI string into natural modern iOS Arabic when Arabic is active.
    /// Gracefully falls back to the English input if no entry is present.
    nonisolated static func t(_ english: String) -> String {
        guard current == .arabic else { return english }
        return arabicStrings[english] ?? english
    }

    /// Translates a format template and formats arguments using `en_US_POSIX` so numbers ALWAYS stay Western `0–9`.
    nonisolated static func f(_ format: String, _ args: CVarArg...) -> String {
        let template = t(format)
        let posix = Locale(identifier: "en_US_POSIX")
        return String(format: template, locale: posix, arguments: args)
    }

    /// Inline bilingual helper when natural Arabic sentence structure differs from English.
    nonisolated static func pick(_ english: String, ar arabic: String) -> String {
        current == .arabic ? arabic : english
    }

    // MARK: - Western Digits, LTR Isolates & Technical Formatting

    private nonisolated static let posixLocale = Locale(identifier: "en_US_POSIX")

    private nonisolated static let decimalFormatterBox: LockedFormatterBox<NumberFormatter> = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        return LockedFormatterBox(f)
    }()

    /// Formats an integer with Western digits (`0–9`) and standard thousands separators (`11,602`),
    /// NEVER Arabic-Indic numerals (`١١٬٦٠٢`).
    nonisolated static func num(_ value: Int) -> String {
        decimalFormatterBox.withFormatter { formatter in
            formatter.string(from: NSNumber(value: value)) ?? "\(value)"
        }
    }

    /// Formats a calendar year (`2024`) with Western digits and NEVER thousands commas or Arabic-Indic digits.
    nonisolated static func year(_ value: Int) -> String {
        String(value)
    }

    /// Wraps a string in Unicode Left-to-Right Isolate (`U+2066` ... `U+2069`) so RTL text engines
    /// NEVER reverse `4.8 MB → 1.8 MB (-61%)`, `0:14 / 1:20`, `2020–2023`, or technical specs.
    nonisolated static func ltr(_ value: String) -> String {
        "\u{2066}\(value)\u{2069}"
    }

    /// Formats a before → after file-size comparison strictly left-to-right with Western digits.
    nonisolated static func sizeArrow(before: Int64, after: Int64, savingsPercent: Int? = nil) -> String {
        let b = ByteSizeFormatter.format(before)
        let a = ByteSizeFormatter.format(after)
        if let pct = savingsPercent, pct > 0 {
            return ltr("\(b) → \(a) (-\(pct)%)")
        }
        return ltr("\(b) → \(a)")
    }

    /// Formats a before → after duration comparison strictly left-to-right (`1:20 → 0:42`).
    nonisolated static func durationArrow(before: TimeInterval, after: TimeInterval) -> String {
        ltr("\(ByteSizeFormatter.formatDuration(before)) → \(ByteSizeFormatter.formatDuration(after))")
    }

    /// Formats a fractional number with `en_US_POSIX` so decimal points and digits stay clean Western (`1.5`, `4.8`).
    nonisolated static func decimal(_ value: Double, places: Int = 1) -> String {
        let safe = value.isFinite ? value : 0
        return String(format: "%.\(places)f", locale: posixLocale, safe)
    }

    /// Formats a zoom multiplier (`1.0×`, `3.0×`) with Western digits.
    nonisolated static func zoomMultiplier(_ scale: CGFloat) -> String {
        let safe = scale.isFinite ? max(1.0, min(5.0, scale)) : 1.0
        return ltr(String(format: "%.1f×", locale: posixLocale, Double(safe)))
    }

    /// Normalizes any Arabic-Indic (`٠-٩`) or Extended Arabic-Indic (`۰-۹`) digits into crisp Western `0–9`.
    nonisolated static func westernDigits(_ string: String) -> String {
        var result = String()
        result.reserveCapacity(string.count)
        for scalar in string.unicodeScalars {
            let v = scalar.value
            if v >= 0x0660 && v <= 0x0669 {
                result.unicodeScalars.append(UnicodeScalar(0x0030 + (v - 0x0660))!)
            } else if v >= 0x06F0 && v <= 0x06F9 {
                result.unicodeScalars.append(UnicodeScalar(0x0030 + (v - 0x06F0))!)
            } else if v == 0x066B {
                result.append(".")
            } else if v == 0x066C {
                result.append(",")
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    // MARK: - Localized Gregorian Dates with Western Digits

    private nonisolated static let dateFormatterBox: LockedFormatterBox<DateFormatter> = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        return LockedFormatterBox(f)
    }()

    nonisolated static func formatDate(
        _ date: Date,
        dateStyle: DateFormatter.Style = .medium,
        timeStyle: DateFormatter.Style = .none
    ) -> String {
        let lang = current
        let raw = dateFormatterBox.withFormatter { f -> String in
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = lang.locale
            f.dateFormat = nil
            f.dateStyle = dateStyle
            f.timeStyle = timeStyle
            return f.string(from: date)
        }
        return westernDigits(raw)
    }

    nonisolated static func formatShortMonthDay(_ date: Date) -> String {
        let lang = current
        let raw = dateFormatterBox.withFormatter { f -> String in
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = lang.locale
            f.dateStyle = .none
            f.timeStyle = .none
            f.setLocalizedDateFormatFromTemplate("MMMd")
            return f.string(from: date)
        }
        return westernDigits(raw)
    }

    nonisolated static func formatMonthDayYear(_ date: Date) -> String {
        formatDate(date, dateStyle: .medium, timeStyle: .none)
    }

    nonisolated static func formatMonthDayTime(_ date: Date) -> String {
        let lang = current
        let raw = dateFormatterBox.withFormatter { f -> String in
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = lang.locale
            f.dateStyle = .none
            f.timeStyle = .none
            f.setLocalizedDateFormatFromTemplate("MMMdjm")
            return f.string(from: date)
        }
        return westernDigits(raw)
    }

    nonisolated static func formatLongDay(_ date: Date) -> String {
        let lang = current
        let raw = dateFormatterBox.withFormatter { f -> String in
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = lang.locale
            f.dateStyle = .none
            f.timeStyle = .none
            f.setLocalizedDateFormatFromTemplate("MMMMd")
            return f.string(from: date)
        }
        return westernDigits(raw)
    }

    nonisolated static func shortMonthName(_ month: Int) -> String {
        let en = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let ar = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]
        guard month >= 1 && month <= 12 else { return "\(month)" }
        return isArabic ? ar[month - 1] : en[month - 1]
    }

    nonisolated static func fullMonthName(_ month: Int) -> String {
        let en = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let ar = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]
        guard month >= 1 && month <= 12 else { return "\(month)" }
        return isArabic ? ar[month - 1] : en[month - 1]
    }

    // MARK: - Grammatical Count Helpers (Natural English & Modern iOS Arabic)

    nonisolated static func arabicCount(
        _ count: Int,
        zero: String? = nil,
        one: String,
        two: String,
        few: String,
        many: String
    ) -> String {
        let n = max(0, count)
        if n == 0 { return zero ?? "0 \(few)" }
        if n == 1 { return one }
        if n == 2 { return two }
        let mod100 = n % 100
        if (3...10).contains(mod100) {
            return "\(num(n)) \(few)"
        }
        return "\(num(n)) \(many)"
    }

    nonisolated static func countItems(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "عنصر واحد", two: "عنصران", few: "عناصر", many: "عنصر")
        }
        return "\(num(count)) \(count == 1 ? "item" : "items")"
    }

    nonisolated static func countPhotos(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "صورة واحدة", two: "صورتان", few: "صور", many: "صورة")
        }
        return "\(num(count)) \(count == 1 ? "photo" : "photos")"
    }

    nonisolated static func countVideos(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "فيديو واحد", two: "فيديوهان", few: "فيديوهات", many: "فيديو")
        }
        return "\(num(count)) \(count == 1 ? "video" : "videos")"
    }

    nonisolated static func countScreenshots(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "لقطة شاشة واحدة", two: "لقطتا شاشة", few: "لقطات شاشة", many: "لقطة شاشة")
        }
        return "\(num(count)) \(count == 1 ? "screenshot" : "screenshots")"
    }

    nonisolated static func countFiles(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "ملف واحد", two: "ملفان", few: "ملفات", many: "ملف")
        }
        return "\(num(count)) \(count == 1 ? "file" : "files")"
    }

    nonisolated static func countWaves(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "دفعة واحدة", two: "دفعتان", few: "دفعات", many: "دفعة")
        }
        return "\(num(count)) \(count == 1 ? "wave" : "waves")"
    }

    nonisolated static func countClusters(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "مجموعة واحدة", two: "مجموعتان", few: "مجموعات", many: "مجموعة")
        }
        return "\(num(count)) \(count == 1 ? "cluster" : "clusters")"
    }

    nonisolated static func countGroups(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "مجموعة واحدة", two: "مجموعتان", few: "مجموعات", many: "مجموعة")
        }
        return "\(num(count)) \(count == 1 ? "group" : "groups")"
    }

    nonisolated static func countOriginals(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "أصل واحد", two: "أصلان", few: "أصول", many: "أصل")
        }
        return "\(num(count)) \(count == 1 ? "original" : "originals")"
    }

    nonisolated static func countSessions(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "عملية واحدة", two: "عمليتان", few: "عمليات", many: "عملية")
        }
        return "\(num(count)) \(count == 1 ? "session" : "sessions")"
    }

    nonisolated static func countMemories(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "ذكرى واحدة", two: "ذكريان", few: "ذكريات", many: "ذكرى")
        }
        return "\(num(count)) \(count == 1 ? "memory" : "memories")"
    }

    nonisolated static func countDuplicates(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "نسخة مكررة واحدة", two: "نسختان مكررتان", few: "نسخ مكررة", many: "نسخة مكررة")
        }
        return "\(num(count)) \(count == 1 ? "duplicate" : "duplicates")"
    }

    nonisolated static func countSimilarShots(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "صورة متشابهة واحدة", two: "صورتان متشابهتان", few: "صور متشابهة", many: "صورة متشابهة")
        }
        return "\(num(count)) similar \(count == 1 ? "shot" : "shots")"
    }

    nonisolated static func countShots(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "لقطة واحدة", two: "لقطتان", few: "لقطات", many: "لقطة")
        }
        return "\(num(count)) \(count == 1 ? "shot" : "shots")"
    }

    nonisolated static func countFolders(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "مجلد واحد", two: "مجلدان", few: "مجلدات", many: "مجلد")
        }
        return "\(num(count)) \(count == 1 ? "folder" : "folders")"
    }

    nonisolated static func countAlbums(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "ألبوم واحد", two: "ألبومان", few: "ألبومات", many: "ألبوم")
        }
        return "\(num(count)) \(count == 1 ? "album" : "albums")"
    }

    nonisolated static func countLivePhotos(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "صورة حية واحدة", two: "صورتان حيتان", few: "صور حية", many: "صورة حية")
        }
        return "\(num(count)) \(count == 1 ? "Live Photo" : "Live Photos")"
    }

    nonisolated static func countYears(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "سنة واحدة", two: "سنتان", few: "سنوات", many: "سنة")
        }
        return "\(num(count)) \(count == 1 ? "year" : "years")"
    }

    nonisolated static func yearsAgo(_ count: Int) -> String {
        if isArabic {
            switch count {
            case 0: return "هذا العام"
            case 1: return "قبل سنة"
            case 2: return "قبل سنتين"
            case 3...10: return "قبل \(num(count)) سنوات"
            default: return "قبل \(num(count)) سنة"
            }
        }
        if count <= 0 { return "This year" }
        return "\(num(count)) \(count == 1 ? "year" : "years") ago"
    }

    nonisolated static func countPasses(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "تمريرة واحدة", two: "تمريرتان", few: "تمريرات", many: "تمريرة")
        }
        return "\(num(count)) \(count == 1 ? "pass" : "passes")"
    }

    nonisolated static func countProtected(_ count: Int) -> String {
        if isArabic {
            return arabicCount(count, one: "عنصر محمي واحد", two: "عنصران محميان", few: "عناصر محمية", many: "عنصر محمي")
        }
        return "\(num(count)) protected"
    }

    /// Formats a media bloat rate cleanly (`18.4 MB/min` / `18.4 MB/دقيقة`).
    nonisolated static func formatBloatRate(_ bytesPerMinute: Double) -> String {
        guard bytesPerMinute.isFinite && bytesPerMinute > 0 else { return "" }
        let mbPerMin = bytesPerMinute / 1_000_000.0
        let unit = isArabic ? "MB/دقيقة" : "MB/min"
        if mbPerMin >= 100 {
            return ltr("\(Int(mbPerMin.rounded())) \(unit)")
        } else if mbPerMin >= 10 {
            return ltr("\(decimal(mbPerMin, places: 1)) \(unit)")
        } else {
            return ltr("\(decimal(mbPerMin, places: 2)) \(unit)")
        }
    }

    /// Formats a wave chunk title (`Wave 1` / `الدفعة 1`).
    nonisolated static func waveNumber(_ number: Int) -> String {
        isArabic ? "الدفعة \(num(number))" : "Wave \(num(number))"
    }

    /// Translates known English media scope noun ("Videos" / "Photos" / "Items") for dynamic sentences.
    nonisolated static func mediaNoun(_ english: String) -> String {
        t(english)
    }

    /// Translates dynamic bucket titles (including `Wave N`, `Year`, `Month Year`, known Smart/Special buckets).
    nonisolated static func localizeBucketTitle(_ title: String) -> String {
        let enFull = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let enShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let arMonths = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]

        if !isArabic {
            // Reverse-normalize any cached/persisted Arabic month+year back to English cleanly
            let tokens = title.split(separator: " ")
            if tokens.count == 2, let yr = Int(tokens[1]), let idx = arMonths.firstIndex(of: String(tokens[0])) {
                return "\(enFull[idx]) \(year(yr))"
            }
            return title
        }

        if let direct = arabicStrings[title] { return direct }
        if title.hasPrefix("Wave "), let numStr = Int(title.dropFirst(5).trimmingCharacters(in: .whitespaces)) {
            return "الدفعة \(num(numStr))"
        }
        // Handle "Title • Wave N" composite titles cleanly
        if title.contains(" • ") {
            let parts = title.components(separatedBy: " • ")
            return parts.map { localizeBucketTitle($0) }.joined(separator: " • ")
        }
        // Handle "Month YYYY" / "Mon YYYY" e.g. "January 2024" or "Jan 2024"
        let tokens = title.split(separator: " ")
        if tokens.count == 2, let yr = Int(tokens[1]) {
            let monthToken = String(tokens[0])
            if let idx = enFull.firstIndex(of: monthToken) {
                return "\(fullMonthName(idx + 1)) \(year(yr))"
            }
            if let idx = enShort.firstIndex(of: monthToken) {
                return "\(shortMonthName(idx + 1)) \(year(yr))"
            }
        }
        // Wrap pure technical resolution badges (e.g. "4K 60fps", "2K / 1440p") in LTR isolate
        if title.contains("fps") || title.contains("1440p") || title.contains("4K") || title.contains("1080p") {
            return ltr(title)
        }
        return title
    }

    // MARK: - Complete English → Natural Modern iOS Arabic Dictionary

    private nonisolated static let arabicStrings: [String: String] = [
        // ── Tabs & Core Navigation ─────────────────────────────────────────────
        "Clean": "الرئيسية",
        "Folders": "المجلدات",
        "Tools": "الأدوات",
        "Settings": "الإعدادات",
        "Done": "تم",
        "Close": "إغلاق",
        "Cancel": "إلغاء",
        "Keep": "إبقاء",
        "Delete": "حذف",
        "Save": "حفظ",
        "Resume": "استئناف",
        "Pause": "إيقاف مؤقت",
        "Stop": "إيقاف",
        "Start": "بدء",
        "Open": "فتح",
        "OK": "حسناً",
        "Clear": "مسح",
        "Reset": "إعادة ضبط",
        "Apply": "تطبيق",
        "Retry": "إعادة المحاولة",
        "Copy": "نسخ",
        "Copied!": "تم النسخ!",
        "Back": "رجوع",
        "All": "الكل",
        "None": "لا شيء",
        "View": "عرض",
        "Browse": "تصفح",
        "Swipe": "تصفح بالسحب",
        "Grid": "شبكة",
        "List": "قائمة",
        "Edit": "تعديل",
        "Share": "مشاركة",
        "Undo": "تراجع",
        "Restore": "استعادة",
        "Refresh": "تحديث",
        "Loading…": "جارٍ التحميل…",
        "Analyzing…": "جارٍ التحليل…",
        "Scanning…": "جارٍ الفحص…",
        "Preparing…": "جارٍ التجهيز…",
        "Deleting…": "جارٍ الحذف…",
        "Saving…": "جارٍ الحفظ…",

        // ── Language Switcher ──────────────────────────────────────────────────
        "Language": "اللغة",
        "Language / اللغة": "اللغة / Language",
        "App Language": "لغة التطبيق",
        "Switches the entire app and layout direction instantly.": "يُبدّل لغة التطبيق واتجاه الواجهة فوراً بدون إعادة تشغيل.",

        // ── Home (`CleanHomeView`) ─────────────────────────────────────────────
        "SwipeClean": "SwipeClean",
        "Trash": "السلة",
        "Net Space Saved": "المساحة المُوفَّرة",
        "Total Space Freed": "إجمالي المساحة المُوفَّرة",
        "Space Saved": "المساحة المُوفَّرة",
        "Verified Freed": "المساحة المُوفَّرة فعلياً",
        "Full Report": "التقرير الكامل",
        "Core Library": "مكتبة الصور",
        "Your Media": "وسائطك",
        "All Media": "جميع الوسائط",
        "Entire photo & video library": "كامل مكتبة الصور والفيديوهات",
        "Videos": "الفيديوهات",
        "Video": "فيديو",
        "Photos": "الصور",
        "Photo": "صورة",
        "Screenshots": "لقطات الشاشة",
        "Screenshot": "لقطة شاشة",
        "Screen Recordings": "تسجيلات الشاشة",
        "Screen Recording": "تسجيل شاشة",
        "ProRAW & RAW": "صور ProRAW و RAW",
        "ProRAW / RAW": "صور ProRAW / RAW",
        "Uncompressed RAW captures": "صور RAW غير مضغوطة",
        "Live Photos": "الصور الحية",
        "Live Photo": "صورة حية",
        "Slow Motion": "الحركة البطيئة",
        "Slo-Mo": "حركة بطيئة",
        "Time-Lapse": "التصوير السريع",
        "Panoramas": "البانوراما",
        "Bursts": "اللقطات المتتابعة",
        "Favorites": "المفضلة",
        "Selfies": "السيلفي",
        "Portraits": "بورتريه",
        "Animated": "صور متحركة",
        "Cinematic": "سينمائي",
        "Items": "العناصر",
        "Item": "عنصر",
        "Photos excl. screenshots": "الصور بدون لقطات الشاشة",
        "Biggest storage savers": "أكبر موفّر للمساحة",
        "Camera & saved images": "صور الكاميرا والصور المحفوظة",
        "Menus, receipts & chats": "قوائم وإيصالات ومحادثات",
        "Captured screen clips": "مقاطع تسجيل الشاشة",
        "On This Day": "في مثل هذا اليوم",
        "Revisit memories & clean old clutter": "استرجع الذكريات ونظّف القديم",
        "Trash Queue": "سلة المحذوفات",
        "Pending Deletion": "بانتظار الحذف",
        "Ready to delete": "جاهز للحذف",
        "Empty Trash": "إفراغ السلة",
        "Review & Delete": "مراجعة وحذف",
        "Active Wave": "دفعة نشطة",
        "Unfinished Shrink Wave": "دفعة ضغط غير مكتملة",
        "Paused Wave": "دفعة متوقفة مؤقتاً",
        "Flush Checkpoint": "نقطة تنظيف الأصول",
        "Wave Running": "جارٍ الضغط الآن",
        "View Live Progress": "عرض التقدم المباشر",
        "Limited Photo Access": "صلاحية وصول محدودة للصور",
        "Select More Photos": "اختيار المزيد من الصور",
        "Add More Photos": "إضافة المزيد من الصور",
        "Measuring library sizes…": "جارٍ حساب أحجام المكتبة…",

        // ── Permission & Banners (`PermissionAndBanners`) ──────────────────────
        "Clean Gigabytes in Minutes": "وفّر جيجابايتات في دقائق",
        "SwipeClean stays 100% private on your iPhone. Nothing is ever uploaded.": "يعمل SwipeClean بخصوصية 100% على جهازك فقط — لا يتم رفع أي صورة أو فيديو.",
        "Allow Photo Library Access": "السماح بالوصول إلى الصور",
        "Photo Access Denied": "تم رفض الوصول إلى الصور",
        "Open iPhone Settings to grant SwipeClean access to your Photos library.": "افتح إعدادات الآيفون لمنح SwipeClean صلاحية الوصول لمكتبة الصور.",
        "Open Settings": "فتح الإعدادات",
        "100% On-Device": "100% على جهازك",
        "Zero Cloud Upload": "بدون رفع للسحابة",
        "Safe Undo & Trash": "تراجع آمن وسلة محذوفات",
        "Your photos stay strictly on your iPhone": "صورك تبقى على جهازك فقط",
        "Every deletion asks Apple's confirmation first": "كل حذف يتطلب تأكيد أبل أولاً",
        "Shrink huge videos & photos in-place with HEVC": "اضغط الفيديوهات والصور الضخمة بكفاءة HEVC",

        // ── Folders Hub (`FoldersHubView`) ─────────────────────────────────────
        "Search folders & albums…": "ابحث في المجلدات والألبومات…",
        "Search albums & folders": "ابحث في الألبومات والمجلدات",
        "Smart Finds": "مجلدات ذكية",
        "App Albums": "ألبومات التطبيقات",
        "Special Media Types": "أنواع الوسائط",
        "My Albums": "ألبوماتي",
        "User Albums": "الألبومات الخاصة",
        "Shared Albums": "الألبومات المشتركة",
        "Heavy Videos": "الفيديوهات الأثقل",
        "Heavy Photos": "الصور الأثقل",
        "Recently Added": "المضافة مؤخراً",
        "Large Files": "الملفات الكبيرة",
        "WhatsApp": "واتساب",
        "Telegram": "تيليجرام",
        "Snapchat": "سناب شات",
        "Instagram": "إنستغرام",
        "TikTok": "تيك توك",
        "X / Twitter": "إكس / تويتر",
        "Messenger": "ماسنجر",
        "Other Apps": "تطبيقات أخرى",
        "No Matching Folders": "لا توجد مجلدات مطابقة",
        "Try a different search keyword.": "جرّب كلمة بحث أخرى.",
        "Uncompressed RAW photos": "صور RAW عالية الحجم",
        "High-FPS clips": "مقاطع بالحركة البطيئة",
        "Motion photos": "صور حية متحركة",
        "Wide stitched shots": "صور بانورامية عريضة",
        "Rapid shot stacks": "مجموعات لقطات متتابعة",
        "GIFs & stickers": "صور متحركة وملصقات",
        "Depth & Portrait photos": "صور بورتريه",
        "Front camera shots": "صور الكاميرا الأمامية",
        "Hearted memories": "الصور المفضلة",
        "Edited Photos": "الصور المعدّلة",
        "View All": "عرض الكل",
        "Show All": "عرض الكل",
        "Folders & Albums": "المجلدات والألبومات",
        "Albums": "الألبومات",
        "Smart Folders": "المجلدات الذكية",
        "Media Types": "أنواع الوسائط",
        "By App": "حسب التطبيق",

        // ── Tools Hub (`ToolsHubView`) ─────────────────────────────────────────
        "Power Tools": "الأدوات الذكية",
        "Smart Radars": "الرادارات الذكية",
        "Storage & Cleanup": "التخزين والتنظيف",
        "Library Tools": "أدوات المكتبة",
        "Storage Command Center": "مركز التحكم بالتخزين",
        "Storage Analytics": "تحليلات التخزين",
        "Full breakdown, footprint & bloat radar": "تفاصيل المساحة وخريطة الملفات الضخمة",
        "Cleanup Ledger": "سجل التنظيف",
        "Verified history of every byte freed": "سجل موثّق لكل مساحة تم توفيرها",
        "Shrink Photos": "ضغط الصور",
        "Shrink Videos": "ضغط الفيديوهات",
        "Shrink Media": "ضغط الوسائط",
        "Batch Shrink": "ضغط دفعي",
        "Quick Shrink": "ضغط سريع",
        "Split Into Waves": "تقسيم لدفعات",
        "Wave Planner": "مخطّط الدفعات",
        "Study & LMS Clutter Radar": "رادار ملفات الدراسة",
        "Madrasati, Moodle, quizzes & dark slides": "مدرستي، مودل، اختبارات وشرائح دراسية",
        "Static-Background Video Radar": "فيديوهات الخلفية الثابتة",
        "Static-screen & talking-head videos": "فيديوهات الخلفية الثابتة والمحاضرات",
        "Junk & Utility Radar": "رادار الصور غير المهمة",
        "Blurry, dark, receipts & utility snaps": "صور مشوشة، مظلمة، إيصالات ومؤقتة",
        "Similar Shots": "الصور المتشابهة",
        "Sync-zoom compare & keep the sharpest": "مقارنة بالتكبير المتزامن وإبقاء الأوضح",
        "Duplicates": "الصور المكررة",
        "Duplicate Finder": "الباحث عن المكررات",
        "Vision near-duplicate photo scanner": "فحص الصور المكررة بالذكاء الاصطناعي",
        "Flatten Edited Originals": "تنظيف النسخ المعدّلة",
        "Reclaim hidden pre-edit originals": "استعادة المساحة من النسخ الأصلية قبل التعديل",
        "Cache Cleaner": "تنظيف الكاش المؤقت",
        "Clear temp scratch & export leftovers": "حذف الملفات المؤقتة وبقايا التصدير",
        "Places Sniper": "حسب الموقع",
        "Clean photos & videos by city": "تنظيف الصور والفيديوهات حسب المدينة",
        "Heavy Days": "الأيام الأثقل",
        "Find days that ate the most storage": "اكتشف الأيام الأكثر استهلاكاً للمساحة",
        "Saved & Junk": "الصور المحفوظة",
        "Saved Junk": "الصور المحفوظة والمبعثرة",
        "Screenshots, memes & app downloads": "لقطات الشاشة والصور المحفوظة من التطبيقات",
        "Apps & Albums": "ألبومات التطبيقات",
        "Browse media saved by messaging apps": "تصفح الوسائط المحفوظة من التطبيقات",
        "Files Cleaner": "منظف الملفات",
        "Files & Downloads Cleaner": "منظف الملفات والتنزيلات",
        "Swipe & clean Downloads and iCloud folders": "تنظيف التنزيلات ومجلدات iCloud بالسحب",
        "Protected Items": "العناصر المحمية",
        "Keep Safe": "حماية",
        "Protected": "محمي",
        "Safe": "محمي",
        "On This Day Memories": "ذكريات مثل هذا اليوم",
        "Browse photos taken on today's date": "تصفح الصور الملتقطة في تاريخ اليوم",
        "Media X-Ray": "فحص الملف",
        "Compression Tuning": "إعدادات الضغط",

        // ── Settings (`SettingsView`) ──────────────────────────────────────────
        "Playback & Audio": "التشغيل والصوت",
        "Default Video Audio": "صوت الفيديو الافتراضي",
        "Unmuted": "بالصوت",
        "Muted": "مكتوم",
        "Start swipe deck videos with sound on or muted.": "بدء تشغيل الفيديوهات بالصوت أو مكتومة تلقائياً.",
        "Compression & Batch Engine": "محرك الضغط والدفعات",
        "Default Compression Quality": "جودة الضغط الافتراضية",
        "Tune video resolution, bitrate & photo caps": "تعديل الدقة ومعدل البت وحدود الصور",
        "Batch Pace": "سرعة الضغط الدفعي",
        "Steady": "هادئ وآمن",
        "Fast": "سريع",
        "Steady Pace": "هادئ وآمن",
        "Fast Pace": "سريع",
        "Steady Pace keeps your iPhone cooler on big batches; Fast uses maximum hardware speed.": "الوضع الهادئ يحافظ على برودة الآيفون في الدفعات الكبيرة؛ السريع يستخدم أقصى سرعة.",
        "Auto-Pause to Flush Originals": "إيقاف تلقائي لتنظيف الأصول",
        "Off": "إيقاف",
        "Every 2 GB": "كل 2 GB",
        "Every 5 GB": "كل 5 GB",
        "Every 10 GB": "كل 10 GB",
        "Pauses big batches periodically so you can delete originals and free iPhone storage mid-run.": "يوقف الدفعات الكبيرة مؤقتاً لحذف الأصول وتوفير المساحة أثناء التشغيل.",
        "Thermal Protection": "الحماية الحرارية",
        "Auto-cool down if iPhone gets warm": "تهدئة تلقائية عند ارتفاع حرارة الآيفون",
        "Background Running": "التشغيل في الخلفية",
        "Keep shrinking briefly when switching apps": "مواصلة الضغط مؤقتاً عند تبديل التطبيقات",
        "Auto OLED Blackout": "التعتيم التلقائي للشاشة",
        "Dims screen to pure black during long waves to save battery and prevent heat.": "يعتم الشاشة للأسود الخالص أثناء الدفعات الطويلة لتوفير البطارية وتقليل الحرارة.",
        "Zero-Spam Notifications": "إشعارات هادئة بدون إزعاج",
        "Silent Milestone Updates": "تحديثات التقدم الصامتة",
        "Silent 25% / 50% / 75% progress alerts while running in background.": "إشعارات صامتة عند 25% و 50% و 75% أثناء التشغيل في الخلفية.",
        "Safety & Protection": "الأمان والحماية",
        "Manage Protected Items": "إدارة العناصر المحمية",
        "Photos & videos locked from all radars and deletion": "صور وفيديوهات محمية من جميع الرادارات والحذف",
        "Local Performance Caches": "الذاكرة المؤقتة المحلية",
        "Library Size Index": "فهرس أحجام المكتبة",
        "Places Geocache": "ذاكرة المواقع والمدن",
        "Rebuild Size Index": "إعادة بناء فهرس الأحجام",
        "Clear Size Cache": "مسح فهرس الأحجام",
        "Clear Places Cache": "مسح ذاكرة المواقع",
        "Clear Library Size Cache?": "مسح فهرس أحجام المكتبة؟",
        "Clear Places Cache?": "مسح ذاكرة المواقع؟",
        "SwipeClean will re-measure asset sizes automatically in the background.": "سيعيد SwipeClean قياس أحجام الوسائط تلقائياً في الخلفية.",
        "City names will be re-resolved next time you open Places Sniper.": "سيتم تحديث أسماء المدن تلقائياً عند فتح أداة «حسب الموقع».",
        "Diagnostics & Logs": "التشخيص والسجلات",
        "Batch Diagnostics Log": "سجل تشخيص الضغط",
        "Inspect skips, retries & encoder telemetry": "مراجعة أسباب التخطي وإعادة المحاولة",
        "Clear Log": "مسح السجل",
        "Copy All": "نسخ الكل",
        "No diagnostics entries yet.": "لا توجد سجلات تشخيص بعد.",
        "Storage Counters": "عدادات المساحة",
        "Reset Verified Storage Counters": "تصفير عدادات المساحة المُوفَّرة",
        "Reset Verified Storage Counters?": "تصفير عدادات المساحة المُوفَّرة؟",
        "This only resets SwipeClean's saved-space counters and ledger. It never deletes any photos or videos.": "سيتم تصفير عدادات المساحة وسجل التنظيف فقط، ولن يتم حذف أي صور أو فيديوهات.",
        "Reset Counters": "تصفير العدادات",
        "About SwipeClean": "عن SwipeClean",
        "Version": "الإصدار",
        "Privacy": "الخصوصية",
        "100% On-Device • Zero Analytics": "100% على جهازك • بدون تتبع",
        "Engine": "المحرك",
        "Native VideoToolbox HEVC & ImageIO HEIC": "ضغط أبل الأصلي HEVC و HEIC",

        // ── Compression Profiles, Presets & Live Photos (`UserPreferences`) ────
        "Visual Match": "أعلى جودة",
        "Balanced": "متوازن",
        "Space Saver": "توفير أقصى",
        "Balanced (12 MP Cap)": "متوازن (حد 12 MP)",
        "Ultra Crisp": "فائق الوضوح",
        "Compact": "مدمج",
        "Maximum Space": "أقصى توفير",
        "Keep Original": "الأصلية",
        "Original": "الأصلية",
        "Original (No Downscale)": "الأصلية (بدون تصغير)",
        "4K Cap": "حد 4K",
        "1080p Cap": "حد 1080p",
        "720p Cap": "حد 720p",
        "Keep Native": "الأصلية",
        "Cap 12 MP (4032px)": "حد 12 MP (4032px)",
        "Cap 8 MP (3264px)": "حد 8 MP (3264px)",
        "Cap 4 MP (2304px)": "حد 4 MP (2304px)",
        "Cap 2K (2560px)": "حد 2K (2560px)",
        "Smart Cap": "الحد الذكي",
        "Auto Smart Cap": "حد ذكي تلقائي",
        "Keep Original (Best for Photos)": "الإبقاء على الدقة الأصلية",
        "1080p (Recommended)": "1080p (مُوصى به)",
        "720p (Max Savings)": "720p (توفير أقصى)",
        "Skip Live Photos": "تخطي الصور الحية",
        "Keep Live Motion": "ضغط مع إبقاء الحركة",
        "Convert to Still": "تحويل لصورة ثابتة",
        "Skip": "تخطي الصور الحية",
        "Keep Motion": "ضغط مع إبقاء الحركة",
        "To Still": "تحويل لصورة ثابتة",
        "Live Photo Handling": "معالجة الصور الحية",
        "Live Photos Mode": "وضع الصور الحية",
        "Leaves Live Photos untouched": "يترك الصور الحية بدون تعديل",
        "Shrinks both still + motion clip while keeping Live Photo playback": "يضغط الصورة ومقطع الحركة مع الحفاظ على تشغيل الصورة الحية",
        "Flattens into a crisp HEIC still photo for maximum savings": "يحوّلها لصورة HEIC ثابتة لتحقيق أقصى توفير للمساحة",
        "Preserve Existing Albums": "الحفاظ على الألبومات الحالية",
        "Keep shrunk copies inside the same user albums": "إبقاء النسخ المضغوطة داخل نفس ألبوماتك",
        "Auto-Album Shrunk Screenshots": "ألبوم تلقائي للقطات المضغوطة",
        "Auto-Album Shrunk Recordings": "ألبوم تلقائي لتسجيلات الشاشة المضغوطة",
        "Skip Already Shrunk": "تخطي المضغوط سابقاً",
        "Automatically skip assets previously compressed by SwipeClean": "تخطي العناصر التي ضغطها SwipeClean مسبقاً",
        "Skip Lean / Efficient Files": "تخطي الملفات الخفيفة تلقائياً",
        "Preserve 60fps Fluidity": "الحفاظ على سلاسة 60fps",
        "Cap 60fps to 30fps for Extra Savings": "خفض 60fps إلى 30fps لتوفير أكبر",
        "Audio Quality": "جودة الصوت",
        "Video Compression": "ضغط الفيديو",
        "Photo Compression": "ضغط الصور",
        "Video Quality": "جودة الفيديو",
        "Photo Quality": "جودة الصور",
        "Resolution Cap": "الحد الأقصى للدقة",
        "Max Resolution": "أقصى دقة",
        "Frame Rate": "معدل الإطارات",
        "Metadata & Albums": "البيانات والألبومات",
        "Dates, GPS locations & Favorites are always preserved.": "يتم الحفاظ دائماً على التاريخ والموقع الجغرافي والمفضلة.",
        "Reset to Recommended Defaults": "استعادة الإعدادات المُوصى بها",
        "Recommended": "مُوصى به",
        "Recommended Defaults": "الإعدادات المُوصى بها",

        // ── Sort Orders & Time Filters (`CoreModels`) ──────────────────────────
        "Newest First": "الأحدث أولاً",
        "Oldest First": "الأقدم أولاً",
        "Largest First": "الأكبر حجماً أولاً",
        "Smallest First": "الأصغر حجماً أولاً",
        "Randomize": "عشوائي",
        "Random": "عشوائي",
        "Shuffle": "خلط عشوائي",
        "Re-Shuffle Now": "إعادة الخلط الآن",
        "Newest": "الأحدث",
        "Oldest": "الأقدم",
        "Largest": "الأكبر",
        "Smallest": "الأصغر",
        "All Time": "كل الأوقات",
        "This Week": "هذا الأسبوع",
        "This Month": "هذا الشهر",
        "Last 30 Days": "آخر 30 يوماً",
        "Last 90 Days": "آخر 90 يوماً",
        "This Year": "هذا العام",
        "All Years": "كل السنوات",
        "Filter by Date": "تصفية حسب التاريخ",
        "Filter by Year": "تصفية حسب السنة",
        "Year / Month": "السنة / الشهر",
        "Sort": "ترتيب",
        "Sort Order": "الترتيب",
        "Filter": "تصفية",
        "Time Machine": "آلة الزمن",
        "Jump to Year or Month": "الانتقال إلى سنة أو شهر",
        "Clear Filter": "إزالة الفلتر",
        "Unknown Date": "تاريخ غير معروف",
        "Unknown year": "سنة غير معروفة",
        "Unknown Location": "موقع غير معروف",

        // ── Trash Queue (`TrashReviewSheet`) ───────────────────────────────────
        "Manual": "محذوف يدوياً",
        "Shrunk": "الأصول المضغوطة",
        "Shrunk Originals": "الأصول المضغوطة",
        "Manual Queue": "المحذوف يدوياً",
        "Flush Shrunk Originals": "حذف الأصول المضغوطة",
        "Delete Manual": "حذف المختار يدوياً",
        "Delete All": "حذف الكل",
        "Restore All": "استعادة الكل",
        "Clear Queue": "إفراغ السلة",
        "Keep All": "إبقاء الكل",
        "Trash Queue Empty": "سلة المحذوفات فارغة",
        "Swipe left on any photo or video, or shrink large files to queue originals here.": "اسحب لليسار على أي صورة أو فيديو، أو اضغط الملفات الكبيرة لتظهر أصولها هنا.",
        "No manual items queued": "لا توجد عناصر محذوفة يدوياً",
        "No shrunk originals waiting": "لا توجد أصول مضغوطة بانتظار الحذف",
        "Apple Photos will ask for confirmation before moving items to Recently Deleted (recoverable for 30 days).": "سيطلب تطبيق الصور تأكيدك قبل نقل العناصر إلى «المحذوفة مؤخراً» (يمكن استعادتها خلال 30 يوماً).",
        "Delete & Free Space": "حذف وتوفير المساحة",
        "Safe Originals": "أصول النسخ المضغوطة",
        "Verified shrunk copy already saved": "تم حفظ النسخة المضغوطة بأمان",
        "Tap any item to inspect or restore": "اضغط على أي عنصر لمعاينته أو استعادته",
        "Restore to Library": "استعادة للمكتبة",

        // ── Storage Command Center & Ledger (`Sources/Analytics/`) ─────────────
        "Storage Breakdown": "تفاصيل التخزين",
        "Library Footprint": "حجم المكتبة",
        "Bloat Radar": "رادار المساحة الضائعة",
        "Top Storage Targets": "أكبر أهداف التوفير",
        "Biggest Space Opportunities": "أكبر فرص توفير المساحة",
        "Verified Savings": "التوفير الموثّق",
        "Deleted": "المحذوف",
        "Shrunk Savings": "وفر الضغط",
        "Net Saved": "صافي التوفير",
        "Earlier (v1–v4) Estimate": "تقدير الإصدارات السابقة (v1–v4)",
        "Legacy Estimate": "تقدير سابق",
        "Footprint History": "سجل حجم المكتبة",
        "Library Size Over Time": "تغيّر حجم المكتبة مع الوقت",
        "Not enough snapshots yet": "لا توجد لقطات كافية بعد",
        "SwipeClean automatically records library footprint snapshots as you clean and shrink.": "يسجّل SwipeClean حجم مكتبتك تلقائياً أثناء التنظيف والضغط.",
        "No Cleanup History Yet": "لا يوجد سجل تنظيف بعد",
        "Every verified deletion and compression wave will be logged here.": "سيتم تسجيل كل عملية حذف وضغط موثّقة هنا.",
        "Total Freed": "إجمالي المُوفَّر",
        "Cleaned": "تم تنظيفه",
        "Before": "قبل",
        "After": "بعد",
        "Saved": "تم توفير",
        "Photo Deletion": "حذف صور",
        "Video Deletion": "حذف فيديوهات",
        "Media Deletion": "حذف وسائط",
        "Photo Shrink": "ضغط صور",
        "Video Shrink": "ضغط فيديوهات",
        "Wave Shrink": "دفعة ضغط",
        "Files Deletion": "حذف ملفات",
        "Cache Cleanup": "تنظيف الكاش",
        "Edited Originals Flattened": "تنظيف النسخ المعدّلة",
        "Trim & Shrink": "قص وضغط",
        "Direct Deletion": "حذف مباشر",
        "Files Cleaner Deletion": "تنظيف الملفات",

        // ── Bucket Detail, Segregator & Grid (`Sources/Buckets/`) ──────────────
        "Start Swiping": "بدء السحب",
        "Resume Swiping": "متابعة السحب",
        "Swipe All": "سحب الكل",
        "Browse Grid": "تصفح الشبكة",
        "Open Grid": "فتح الشبكة",
        "Sub-Folders": "المجلدات الفرعية",
        "Smart Sub-Folders": "مجلدات فرعية ذكية",
        "By Year": "حسب السنة",
        "By Size": "حسب الحجم",
        "By Duration": "حسب المدة",
        "By Type": "حسب النوع",
        "By Month": "حسب الشهر",
        "Huge (> 250 MB)": "ضخمة (أكبر من 250 MB)",
        "Large (50–250 MB)": "كبيرة (50–250 MB)",
        "Medium (10–50 MB)": "متوسطة (10–50 MB)",
        "Small (< 10 MB)": "صغيرة (أقل من 10 MB)",
        "Heavy (> 8 MB)": "ثقيلة (أكبر من 8 MB)",
        "Medium (2–8 MB)": "متوسطة (2–8 MB)",
        "Light (< 2 MB)": "خفيفة (أقل من 2 MB)",
        "Long (> 3 min)": "طويلة (أكثر من 3 دقائق)",
        "Medium (30s–3m)": "متوسطة (30ث–3د)",
        "Short (< 30s)": "قصيرة (أقل من 30ث)",
        "Reviewed": "تمت مراجعتها",
        "Remaining": "المتبقي",
        "Unreviewed": "لم تُراجع",
        "Progress": "التقدم",
        "Reset Progress": "إعادة التقدم",
        "Reset Folder Progress?": "إعادة تعيين تقدم هذا المجلد؟",
        "Reviewed items will reappear in the swipe deck. Nothing is deleted.": "ستظهر العناصر المراجعة مجدداً في شاشة السحب بدون حذف أي ملف.",
        "Select": "تحديد",
        "Select All": "تحديد الكل",
        "Deselect All": "إلغاء التحديد",
        "Drag across thumbnails to select": "اسحب إصبعك فوق الصور للتحديد السريع",
        "Queue to Trash": "نقل للسلة",
        "Add to Trash": "نقل للسلة",
        "Shrink Selected": "ضغط المحدد",
        "No Media Found": "لا توجد وسائط",
        "This folder has no matching photos or videos.": "لا يحتوي هذا المجلد على صور أو فيديوهات مطابقة.",
        "No items match the current filter.": "لا توجد عناصر تطابق الفلتر الحالي.",

        // ── Swipe Deck & Trim (`Sources/Deck/`) ────────────────────────────────
        "KEEP": "إبقاء",
        "TRASH": "حذف",
        "PROTECT": "حماية",
        "All Caught Up!": "أحسنت! انتهيت من المراجعة",
        "You've reviewed every item in this folder.": "لقد راجعت جميع العناصر في هذا المجلد.",
        "Review Trash": "مراجعة السلة",
        "Review Again": "المراجعة من جديد",
        "Re-review Reviewed Items": "إعادة مراجعة الكل",
        "Start Over": "البدء من جديد",
        "Back to Folder": "العودة للمجلد",
        "Back to Home": "العودة للرئيسية",
        "Grab Frame": "حفظ لقطة",
        "Save Still": "حفظ لقطة",
        "Frame Saved!": "تم حفظ اللقطة!",
        "Saved to Photos": "تم الحفظ في الصور",
        "Could not grab frame": "تعذر حفظ اللقطة",
        "Trim": "قص",
        "Trim & Shrink Video": "قص وضغط الفيديو",
        "Trim Video": "قص الفيديو",
        "START": "البداية",
        "END": "النهاية",
        "NEW DURATION": "المدة الجديدة",
        "ORIGINAL": "الأصلي",
        "ESTIMATED": "المتوقع",
        "Trim & Save Copy": "قص وحفظ نسخة",
        "Save Trimmed & Shrunk Copy": "حفظ النسخة المقصوصة والمضغوطة",
        "Trimming & Shrinking…": "جارٍ القص والضغط…",
        "Queue Original to Trash": "نقل الأصل للسلة",
        "Keep Original Too": "الإبقاء على الأصل أيضاً",
        "Trimmed Copy Saved!": "تم حفظ النسخة المقصوصة!",
        "Drag handles to trim start & end": "اسحب المقبضين لتحديد البداية والنهاية",
        "Tap to play / pause": "اضغط للتشغيل أو الإيقاف المؤقت",
        "Hold right side for 2× speed": "اضغط مطولاً للتسريع 2×",
        "2× Speed": "سرعة 2×",
        "Downloading from iCloud…": "جارٍ التنزيل من iCloud…",
        "iCloud Only": "في iCloud فقط",
        "Protected (Keep Safe)": "محمي (لن يُحذف)",
        "Removed from Keep Safe": "تم إلغاء الحماية",
        "Marked Keep Safe": "تمت الحماية بنجاح",
        "Already Shrunk": "مضغوط مسبقاً",
        "Jump to Date": "الانتقال لتاريخ",
        "All Dates": "كل التواريخ",
        "Shrink This": "ضغط هذا الملف",
        "Inspect X-Ray": "فحص الملف",
        "Add to Keep Safe": "إضافة للحماية",
        "Remove Keep Safe": "إلغاء الحماية",
        "Open in Trim & Shrink": "فتح في القص والضغط",
        "No more items to undo": "لا توجد خطوات للتراجع",

        // ── Media X-Ray Inspector (`Sources/Compression/MediaXRayInspectorView`) ─
        "Media X-Ray Inspector": "فحص تفاصيل الملف",
        "File & Format": "الملف والصيغة",
        "Dimensions": "الأبعاد",
        "Resolution": "الدقة",
        "File Size": "حجم الملف",
        "Codec": "الترميز",
        "Color Profile": "نطاق الألوان",
        "Frame Rate (FPS)": "معدل الإطارات",
        "Bitrate": "معدل البت",
        "Duration": "المدة",
        "Bloat Rate": "معدل الحجم",
        "Bloat Rate (MB/min)": "معدل الحجم (MB/دقيقة)",
        "Capture Date": "تاريخ الالتقاط",
        "Location": "الموقع",
        "Albums Membership": "الألبومات",
        "Asset Type": "نوع الوسائط",
        "Resources": "موارد الملف",
        "Estimated Shrink Potential": "توقع التوفير بالضغط",
        "Already Efficient": "مضغوط بكفاءة بالفعل",
        "High Compression Potential": "فرصة توفير كبيرة",
        "Moderate Compression Potential": "فرصة توفير متوسطة",
        "Edited Version Detected": "توجد نسخة معدّلة (أصل مخفي)",
        "Original + Edited resources stored": "يخزّن النسخة الأصلية والمعدّلة معاً",
        "Live Photo Pair": "صورة حية (صورة + فيديو)",
        "Shrink This Item Now": "ضغط هذا الملف الآن",
        "Inspecting file headers…": "جارٍ فحص بيانات الملف…",
        "Unknown": "غير معروف",
        "Yes": "نعم",
        "No": "لا",

        // ── Compression Skip Reasons & Errors ──────────────────────────────────
        "Already shrunk by SwipeClean": "مضغوط مسبقاً بواسطة SwipeClean",
        "Already lean & efficient": "حجمه صغير ومضغوط بكفاءة بالفعل",
        "Live Photo skipped (per settings)": "تم تخطي الصورة الحية (حسب الإعدادات)",
        "Skipped (tiny savings)": "تم التخطي (التوفير ضئيل جداً)",
        "Skipped (already optimal)": "تم التخطي (الحجم مثالي بالفعل)",
        "iCloud download timed out": "انتهت مهلة التنزيل من iCloud",
        "Photo data unavailable (check iCloud connection)": "تعذر تحميل بيانات الصورة (تحقق من اتصال iCloud)",
        "Video unavailable (check iCloud connection)": "تعذر تحميل الفيديو (تحقق من اتصال iCloud)",
        "Video has no playable video track": "الفيديو لا يحتوي على مسار مرئي صالح",
        "Unsupported RAW or image format": "صيغة الصورة غير مدعومة",
        "Not enough free iPhone storage for temporary export": "لا توجد مساحة فارغة كافية على الآيفون للتصدير المؤقت",
        "Downloading from iCloud": "جارٍ التنزيل من iCloud",
        "Encoding HEVC…": "جارٍ الضغط بـ HEVC…",
        "Encoding HEIC…": "جارٍ الضغط بـ HEIC…",
        "Saving to Photos…": "جارٍ الحفظ في الصور…",

        // ── Shrink Hub, Wave Planner & Active Wave Runner (`Sources/Waves/`) ───
        "Shrink Hub": "مركز الضغط",
        "Choose how you want to shrink this folder": "اختر طريقة ضغط هذا المجلد",
        "Quick Shrink vs Split Into Waves": "ضغط سريع أو تقسيم لدفعات",
        "Mode": "الوضع",
        "How Many to Shrink": "العدد المطلوب ضغطه",
        "Largest First (Best ROI)": "الأكبر حجماً أولاً (أعلى توفير)",
        "Custom": "مخصص",
        "Custom Count": "عدد مخصص",
        "Enter Count": "أدخل العدد",
        "Estimated Savings": "التوفير المتوقع",
        "Estimated Time": "الوقت المتوقع",
        "Originals Safety": "أمان الأصول",
        "Originals are never auto-deleted — they move safely to Trash Queue (Shrunk tab) so you confirm deletion once.": "لا تُحذف الأصول تلقائياً أبداً — تنتقل بأمان إلى تبويب «الأصول المضغوطة» في السلة لتأكيد الحذف متى شئت.",
        "Live Photo Strategy": "خيار الصور الحية",
        "Nothing Left to Shrink": "لا توجد عناصر متبقية للضغط",
        "All items here are already shrunk or lean.": "جميع العناصر هنا مضغوطة مسبقاً أو ذات حجم مثالي.",
        "Start Quick Shrink": "بدء الضغط السريع",
        "Open Wave Planner": "فتح مخطّط الدفعات",
        "Tune Quality": "تعديل الجودة",
        "Compression Settings": "إعدادات الضغط",
        "Split Strategy": "طريقة التقسيم",
        "By Item Count": "حسب العدد",
        "By Data Size": "حسب الحجم",
        "By Number of Waves": "حسب عدد الدفعات",
        "Wave Size": "حجم الدفعة",
        "Exclude Already Shrunk": "استبعاد المضغوط سابقاً",
        "Planned Waves": "الدفعات المخططة",
        "Completed": "مكتملة",
        "In Progress": "قيد التنفيذ",
        "Pending": "بانتظار البدء",
        "Paused": "متوقفة مؤقتاً",
        "Preview": "معاينة",
        "Start Wave": "بدء الدفعة",
        "Resume Wave": "استئناف الدفعة",
        "Re-Run": "إعادة التشغيل",
        "Reset Plan": "إعادة تخطيط",
        "Delete Plan": "حذف الخطة",
        "Shrink Batch": "دفعة الضغط",
        "OLED Blackout": "تعتيم الشاشة",
        "Tap anywhere to wake screen": "اضغط في أي مكان لإضاءة الشاشة",
        "Shrinking quietly in pure OLED black…": "جارٍ الضغط بهدوء مع توفير البطارية…",
        "Thermal Guard": "الحماية الحرارية",
        "Cool": "بارد",
        "Warm (pacing)": "دافئ (تهدئة ذكية)",
        "Cooling down…": "جارٍ التبريد…",
        "Pause Batch": "إيقاف مؤقت",
        "Resume Batch": "استئناف الضغط",
        "Switch to Steady": "التبديل للهادئ",
        "Switch to Steady Pace": "التبديل للوضع الهادئ",
        "Switch to Fast": "التبديل للسريع",
        "Stop & Keep": "إيقاف وحفظ التقدم",
        "Stop & Keep Progress": "إيقاف وحفظ التقدم",
        "Cancel & Discard": "إلغاء وتجاهل",
        "Clear Originals": "حذف الأصول",
        "Flush Wave Originals Now": "حذف أصول هذه الدفعة الآن",
        "Flush Originals Now": "حذف الأصول الآن",
        "Flush Later in Trash Queue": "لاحقاً من سلة المحذوفات",
        "Wave Complete!": "اكتملت الدفعة!",
        "Batch Stopped — Progress Saved": "تم الإيقاف وحفظ التقدم",
        "Skipped": "تم تخطيها",
        "Failed": "فشلت",
        "Recent Activity": "آخر الملفات المعالجة",
        "No items processed yet": "لم تُعالج عناصر بعد",
        "View Summary": "عرض الملخص",
        "Low Storage Safety Pause": "إيقاف احترازي لقلة المساحة",
        "Free space on iPhone is running low. Clear flushed originals below to continue safely.": "المساحة المتبقية على الآيفون منخفضة. احذف الأصول أدناه لإكمال الضغط بأمان.",
        "Flush Checkpoint Reached": "وصلنا لنقطة تنظيف الأصول",
        "Clear your processed originals now to free up storage immediately, then resume.": "احذف الأصول المضغوطة الآن لتحرير المساحة فوراً ثم استأنف الضغط.",
        "Paused by iOS Background Limit": "أوقف النظام الدفعة مؤقتاً في الخلفية",
        "Tap Resume to pick up cleanly right where you left off.": "اضغط «استئناف» للمتابعة من نفس النقطة تماماً.",
        "Thermal Pause": "توقف مؤقت للتبريد",
        "Your iPhone got warm. Let it cool for a moment or switch to Steady Pace.": "ارتفعت حرارة الآيفون قليلاً. اتركه يبرد للحظات أو بدّل للوضع الهادئ.",
        "Paused by User": "متوقف مؤقتاً",
        "Ready whenever you want to continue.": "جاهز للاستئناف متى شئت.",
        "Hide": "إخفاء",
        "Minimize": "تصغير",
        "Keep Running in Background": "متابعة في الخلفية",
        "Clear Originals & Resume": "حذف الأصول والاستئناف",
        "Just Resume": "استئناف بدون حذف",
        "Confirm Stop Batch?": "إيقاف الدفعة الآن؟",
        "All items already shrunk stay safely saved in your Photos library.": "جميع العناصر التي تم ضغطها ستبقى محفوظة بأمان في مكتبة الصور.",

        // ── Notifications (`BatchNotificationManager`) ─────────────────────────
        "SwipeClean — Shrinking in Progress": "SwipeClean — جارٍ الضغط",
        "SwipeClean — Batch Complete!": "SwipeClean — اكتملت الدفعة!",
        "SwipeClean — Ready to Flush Originals": "SwipeClean — حان وقت حذف الأصول",
        "SwipeClean — Batch Paused": "SwipeClean — توقف الضغط مؤقتاً",
        "Tap to resume cleanly where you left off.": "اضغط للاستئناف من نفس النقطة تماماً.",
        "Clear originals in Trash Queue, then continue.": "احذف الأصول المضغوطة من السلة ثم استأنف الضغط.",
        "All set! Open SwipeClean to review your savings.": "اكتمل كل شيء! افتح SwipeClean لمراجعة المساحة المُوفَّرة.",

        // ── Edited Originals Flattener (`EditedOriginalsView` & Service) ───────
        "Edited Originals": "النسخ المعدّلة",
        "Scan for Edited Originals": "فحص الصور المعدّلة",
        "Re-Scan": "إعادة الفحص",
        "Flatten Selected": "تنظيف المحدد",
        "Flatten All": "تنظيف الكل",
        "How Flattening Works": "كيف يعمل التنظيف؟",
        "When you crop, mark up, or filter a photo in Apple Photos, iOS keeps the hidden full-size unedited original forever. Flattening saves your final edited look as a crisp HEIC copy and queues the bloated original+edit bundle to Trash.": "عند قص صورة أو تعديلها في تطبيق الصور، يحتفظ النظام بالنسخة الأصلية الكاملة للأبد. تقوم هذه الأداة بحفظ تعديلك النهائي كصورة HEIC عالية الجودة ونقل الأصل المخفي للسلة.",
        "No Hidden Edited Originals": "لا توجد نسخ أصلية مخفية",
        "Your edited photos aren't hoarding extra hidden storage.": "صورك المعدّلة لا تستهلك مساحة مخفية إضافية.",
        "Edited Photos Found": "صور معدّلة تم رصدها",
        "Potential Reclaim": "المساحة الممكن توفيرها",
        "Reclaimable": "قابل للتوفير",
        "Keep Safe (Ignore)": "حماية (تجاهل)",
        "Flattening…": "جارٍ التنظيف…",
        "Flattening Complete!": "اكتمل تنظيف النسخ المعدّلة!",
        "Hidden original bloat queued to Trash (Shrunk tab).": "تم نقل الأصول المخفية إلى سلة المحذوفات (الأصول المضغوطة).",

        // ── Cache Cleaner (`CacheCleanerView` & Service) ───────────────────────
        "App Storage & Cache": "ذاكرة التطبيق والكاش",
        "Clean Temp Cache Now": "تنظيف الكاش المؤقت الآن",
        "Temp & Scratch Files": "الملفات المؤقتة وبقايا التصدير",
        "Photo & Video Index Cache": "فهرس أحجام المكتبة",
        "System URL & Image Cache": "كاش الصور والذاكرة",
        "Safe to Clean": "آمن للتنظيف",
        "Never Touches Your Photos": "لا يمس صورك أو فيديوهاتك أبداً",
        "Only clears SwipeClean's own temporary export files and local caches. Your Photos library and saved progress stay 100% untouched.": "يمسح فقط ملفات التصدير المؤقتة والكاش الداخلي للتطبيق. مكتبة صورك وتقدمك محفوظان 100%.",
        "iPhone Storage Tip": "نصيحة لمساحة الآيفون",
        "Check iOS Storage": "مراجعة مساحة الآيفون",
        "Why System Data grows on iOS": "لماذا يكبر حجم «بيانات النظام» في الآيفون؟",
        "After deleting large batches in SwipeClean, remember to empty Apple Photos → Recently Deleted so iOS reclaims the gigabytes immediately.": "بعد حذف دفعات كبيرة في SwipeClean، تذكّر إفراغ «المحذوفة مؤخراً» في تطبيق الصور لاستعادة المساحة فوراً.",
        "Cache Already Clean": "الكاش نظيف بالفعل",
        "Zero leftover scratch files found.": "لا توجد ملفات مؤقتة متبقية.",
        "Cleaning…": "جارٍ التنظيف…",
        "Cache Cleaned!": "تم تنظيف الكاش!",
        "Clean All Safe Caches": "تنظيف كل الكاش الآمن",

        // ── Study & LMS Clutter Radar (`StudyClutterView` & Service) ───────────
        "Study Clutter Radar": "رادار ملفات الدراسة",
        "Scan Library": "بدء الفحص",
        "Scan Study Clutter": "فحص ملفات الدراسة",
        "Stop Scan": "إيقاف الفحص",
        "Stop & Show Found": "إيقاف وعرض النتائج",
        "Madrasati": "منصة مدرستي",
        "Moodle & Quizzes": "مودل والاختبارات",
        "Dark Slides & Problems": "الشرائح والمسائل الداكنة",
        "White Notes & Questions": "الملخصات والأسئلة",
        "Study Screen Recordings": "تسجيلات الدروس",
        "Madrasati Portals": "منصة مدرستي",
        "LMS & Quizzes": "الاختبارات والمنصات",
        "Dark Slides": "شرائح داكنة",
        "White Notes": "ملخصات وأسئلة",
        "Study Clips": "تسجيلات دراسية",
        "Protected by Camera Shield": "محمي بدرع صور الكاميرا",
        "Real family & camera photos are automatically protected via EXIF checks.": "صور العائلة والكاميرا محمية تلقائياً عبر فحص بيانات الكاميرا.",
        "No Study Clutter Found": "لم يتم العثور على ملفات دراسية",
        "No study screenshots, slides, or LMS clips matched this filter.": "لم تتطابق أي لقطات دراسية أو شرائح أو تسجيلات مع هذا الفلتر.",
        "Queue Cluster to Trash": "نقل المجموعة للسلة",
        "Queue All to Trash": "نقل الكل للسلة",
        "Queue Selected to Trash": "نقل المحدد للسلة",
        "Keep All Safe": "حماية الكل",
        "Keep Safe (Won't Appear Again)": "حماية (لن يظهر مجدداً)",
        "Include iCloud Thumbnails": "تضمين مصغرات iCloud",
        "Local Only (Fast)": "المحلي فقط (سريع)",
        "MCQ Options": "اختيار من متعدد",
        "Q&A": "أسئلة وأجوبة",
        "Question List": "قائمة أسئلة",

        // ── Static-Background Video Radar (`StaticVideoRadarView` & Service) ───
        "Static Video Radar": "فيديوهات الخلفية الثابتة",
        "Scan Static Videos": "فحص الفيديوهات الثابتة",
        "Ultra-Static": "ثابت جداً",
        "Talking Head / Slides": "شرح / شرائح",
        "Screen / Lecture": "شاشة / محاضرة",
        "Mid": "المنتصف",
        "End": "النهاية",
        "Stillness": "نسبة الثبات",
        "Shrink Video": "ضغط الفيديو",
        "Shrink Selected Videos": "ضغط الفيديوهات المحددة",
        "No Static-Background Videos Found": "لم يتم العثور على فيديوهات ثابتة",
        "Try widening the year filter or lowering minimum duration.": "جرّب توسيع فلتر السنة أو تقليل الحد الأدنى للمدة.",
        "Minimum Duration": "الحد الأدنى للمدة",
        "High Bloat": "حجم مبالغ فيه",
        "Extreme Bloat": "حجم ضخم جداً",
        "Huge Shrink Potential": "توفير ضخم بالضغط",
        "Inspect & Play": "معاينة وتشغيل",
        "≥ 45s": "45 ث فأكثر",
        "≥ 1 min": "1 د فأكثر",
        "≥ 2 min": "2 د فأكثر",
        "≥ 5 min": "5 د فأكثر",
        "All Static": "الكل",
        "Music / Lyrics": "أغاني / كلمات",
        "Slides / Lectures": "شرائح / محاضرات",
        "Pure Static": "ثابت تماماً",
        "Lyrics / Overlay": "كلمات / حركة خفيفة",
        "Static / Mid Swap": "ثابت / تبديل بالمنتصف",
        "Size pending": "الحجم قيد الحساب",
        "%@%% static • %@ • %@": "ثبات %@%% • %@ • %@",
        "%@ • %@ • %@%% static": "%@ • %@ • ثبات %@%%",
        "Catches song, lyric, album-cover videos, and static lecture recordings by analyzing 4 fade-proof inner frames (20%–80%) with lyric-tolerant background detection.": "يكتشف فيديوهات الأغاني والكلمات والأغلفة الثابتة وتسجيلات المحاضرات بتحليل 4 لقطات داخلية (\u{2066}20%–80%\u{2069}) تتجاهل التلاشي والكلمات المتحركة.",
        "Minimum Video Length": "أقل مدة للفيديو",
        "%@ matching videos": "%@ فيديو مطابق",
        "Include iCloud": "تضمين iCloud",
        "Off by default to protect cellular data. Streams fast proxies with a per-video timeout guard when enabled.": "متوقف افتراضياً لتوفير بيانات الجوال. عند التفعيل يستخدم البث السريع مع مهلة أمان لكل فيديو.",
        "Wi-Fi is recommended for large iCloud libraries.": "يُنصح باستخدام Wi-Fi لمكتبات iCloud الكبيرة.",
        "Favorites & %@ Keep Safe items are automatically excluded.": "يتم استبعاد المفضلة و%@ عنصر محمي تلقائياً.",
        "Manage": "إدارة",
        "Scan %@ Videos": "فحص %@ فيديو",
        "Starting Static Video Radar…": "جارٍ بدء رادار الفيديوهات الثابتة…",
        "Analyzing video timelines…": "جارٍ تحليل الفيديوهات…",
        "Analyzing local & iCloud videos…": "جارٍ تحليل الفيديوهات المحلية و iCloud…",
        "Cooling down iPhone…": "جارٍ تبريد الآيفون…",
        "Cooling Down Briefly…": "تبريد سريع للجهاز…",
        "Analyzing Video Timelines…": "جارٍ تحليل الفيديوهات…",
        "Scanning Local & iCloud Videos…": "جارٍ فحص الفيديوهات المحلية و iCloud…",
        "Scanned %@ of %@ • Found %@": "تم فحص %@ من %@ • عُثر على %@",
        "%@ iCloud videos skipped (local-only)": "تم تخطي %@ فيديو في iCloud (محلي فقط)",
        "%@ iCloud videos timed out or skipped": "تم تخطي %@ فيديو في iCloud لانتهاء المهلة",
        "Cancel Scan": "إلغاء الفحص",
        "No Static Videos Found": "لم يُعثر على فيديوهات بخلفية ثابتة",
        "No static song, lyric, or slide videos (%@) matched in %@.": "لا توجد فيديوهات أغاني أو كلمات أو شرائح (%@) مطابقة في %@.",
        "1 iCloud video was skipped. Turn on Include iCloud (recommended on Wi-Fi) to scan it.": "تم تخطي فيديو واحد في iCloud. فعّل «تضمين iCloud» (يُنصح على Wi-Fi) لفحصه.",
        "%@ iCloud videos were skipped. Turn on Include iCloud (recommended on Wi-Fi) to scan them.": "تم تخطي %@ فيديو في iCloud. فعّل «تضمين iCloud» (يُنصح على Wi-Fi) لفحصها.",
        "Include iCloud & Rescan": "تضمين iCloud وإعادة الفحص",
        "1 iCloud video timed out or was unavailable and was skipped.": "تم تخطي فيديو واحد في iCloud بسبب انتهاء المهلة أو عدم التوفر.",
        "%@ iCloud videos timed out or were unavailable and were skipped.": "تم تخطي %@ فيديو في iCloud بسبب انتهاء المهلة أو عدم التوفر.",
        "Adjust Filters": "تعديل الفلاتر",
        "Adjust Scan Filters": "تعديل فلاتر الفحص",
        "No videos in this category.": "لا توجد فيديوهات في هذا التصنيف.",
        "Scanned %@ of %@ videos": "تم فحص %@ من %@ فيديو",
        "Found %@ static • %@": "عُثر على %@ ثابت • %@",
        "Stop & Review": "إيقاف ومراجعة",
        "%@ Static Videos • %@": "%@ فيديو بخلفية ثابتة • %@",
        "Stopped early • Sorted Largest File First. Tap any filmstrip to play.": "توقف مبكر • مرتبة حسب الأكبر حجماً. اضغط الشريط للتشغيل.",
        "Sorted Largest File First • Tap any filmstrip to play with audio.": "مرتبة حسب الأكبر حجماً • اضغط أي شريط للتشغيل مع الصوت.",
        "Keep video safe": "حماية الفيديو",
        "Queue video to Trash": "نقل الفيديو للسلة",
        "Keep Safe (%@)": "حماية (%@)",
        "Trash %@ • %@": "سلة (%@) • %@",
        "Trash %@": "نقل للسلة (%@)",
        "Locked %@ in Keep Safe.": "تمت حماية %@.",
        "Queued %@ to Trash (Manual).": "تمت إضافة %@ إلى سلة المحذوفات.",
        "Shrink": "ضغط",
        "Preview Video": "معاينة الفيديو",
        "Media Unavailable": "الوسائط غير متوفرة",
        "Shrunk original queued to Trash (Shrunk tab).": "تم نقل الأصل المضغوط إلى السلة (الأصول المضغوطة).",
        "Compressed copy saved. Video removed from radar.": "تم حفظ النسخة المضغوطة وإزالة الفيديو من الرادار.",
        "Scan Error": "خطأ في الفحص",
        "Something went wrong.": "حدث خطأ ما.",

        // ── Junk & Utility Radar (`JunkRadarView` & Service) ───────────────────
        "Junk Radar": "رادار الصور غير المهمة",
        "Scan Junk Photos": "فحص الصور غير المهمة",
        "Blurry": "مشوشة",
        "Too Dark": "مظلمة جداً",
        "Overexposed": "ساطعة جداً",
        "Pocket / Blank": "جيب / فارغة",
        "Receipts & Docs": "إيصالات ومستندات",
        "Receipts": "إيصالات",
        "Text & Info": "نصوص ومعلومات",
        "Blurry Shots": "صور مشوشة",
        "Dark / Pocket": "مظلمة / جيب",
        "Bright / Washed": "ساطعة / باهتة",
        "No Junk Photos Found": "لم يتم العثور على صور غير مهمة",
        "Your library looks crisp and clean for this filter!": "مكتبتك نظيفة وواضحة ضمن هذا الفلتر!",
        "Tap a photo to inspect full-screen, or tap the checkmark to select.": "اضغط على أي صورة لمعاينتها بالحجم الكامل، أو اضغط علامة التحديد لاختيارها.",
        "Select All Visible": "تحديد كل الظاهر",
        "Clear Selection": "إلغاء التحديد",

        // ── Similar Shots (`SimilarShotsView` & Service) ───────────────────────
        "Scan Similar Shots": "فحص الصور المتشابهة",
        "Strict": "دقيق",
        "Loose": "مرن",
        "Compare Zoom": "مقارنة بالتكبير",
        "Sync Zoom Compare": "مقارنة بالتكبير المتزامن",
        "Best": "الأفضل",
        "Best Shot": "أفضل لقطة",
        "Favorite": "مفضلة",
        "Extra": "إضافية",
        "Keep Best & Trash Rest": "إبقاء الأفضل وحذف الباقي",
        "Keep Selected & Queue Rest to Trash": "إبقاء المحدد ونقل الباقي للسلة",
        "All Selected to Keep": "جميعها محددة للإبقاء",
        "Keep All & Protect": "إبقاء وحماية الكل",
        "Protect All": "حماية الكل",
        "Favorited photos are locked as Keep and cannot be trashed.": "الصور المفضلة محمية تلقائياً ولا يمكن نقلها للسلة.",
        "Keep Safe photos are locked as Keep and cannot be trashed.": "الصور المحمية مقفلة على الإبقاء ولا يمكن نقلها للسلة.",
        "No Similar Shots Found": "لم يتم العثور على صور متشابهة",
        "Try switching to Balanced or Loose sensitivity, or scan a wider year range.": "جرّب التبديل إلى الحساسية المتوازنة أو المرنة، أو وسّع نطاق السنوات.",
        "Close Compare Stage": "إغلاق شاشة المقارنة",
        "Switch split orientation": "تبديل اتجاه التقسيم",
        "Reset zoom to 1x": "إعادة التكبير إلى 1×",
        "Quick Smart Clean": "تنظيف ذكي سريع",
        "Keep All Best & Queue Extras": "إبقاء الأفضل في كل المجموعات ونقل الباقي",
        "Pinch & pan any photo — all panes zoom in sync": "كبّر وحرّك أي صورة لتتكبّر جميع الصور معاً بالتزامن",
        "Neural Engine Active": "محرك الذكاء العصبي مفعّل",
        "Vision Sharpness Active": "محرك تحليل الحدة مفعّل",
        "Time Window": "الفاصل الزمني",
        "Sensitivity": "الحساسية",
        "Collapse shot details": "إخفاء التفاصيل",
        "Expand shot details": "عرض التفاصيل",

        // ── Duplicates (`Sources/Tools/Duplicates/`) ───────────────────────────
        "Latest 500": "أحدث 500 صورة",
        "Latest 1,000": "أحدث 1,000 صورة",
        "Nearly identical photos & re-saves": "صور متطابقة تقريباً أو معاد حفظها",
        "Recommended — bursts & near-duplicates": "مُوصى به — اللقطات المتتابعة والمكررة",
        "Similar scenes, angles & lighting": "مشاهد وزوايا وإضاءة متقاربة",
        "Analyzing photos with Vision…": "جارٍ تحليل الصور بالذكاء الاصطناعي…",
        "Grouping similar photos…": "جارٍ تجميع الصور المتشابهة…",
        "Scan for Duplicates": "فحص الصور المكررة",
        "Keep Best & Queue Duplicates": "إبقاء الأفضل ونقل المكررات للسلة",
        "Inspect Photo": "معاينة الصورة",
        "Photo Unavailable": "الصورة غير متوفرة",
        "No Duplicates Found": "لم يتم العثور على صور مكررة",
        "Try selecting a larger scope or switching strictness to Balanced or Loose.": "جرّب نطاقاً أوسع أو بدّل الدقة إلى «متوازن» أو «مرن».",
        "Scan Scope": "نطاق الفحص",
        "Strictness": "دقة التطابق",

        // ── Radar Shared Components (`RadarSharedComponents`) ──────────────────
        "Protect": "حماية",
        "Unprotect": "إلغاء الحماية",
        "Remove Protection": "إلغاء الحماية",
        "No Protected Items": "لا توجد عناصر محمية",
        "Tap Keep Safe on any photo or video to hide it from every radar and prevent accidental deletion.": "اضغط «حماية» على أي صورة أو فيديو لإخفائه من جميع الرادارات وحمايته من الحذف بالخطأ.",
        "Clear All Protection": "إزالة الحماية عن الكل",
        "Protected Photos & Videos": "الصور والفيديوهات المحمية",
        "Preview Item": "معاينة العنصر",
        "Item Unavailable": "العنصر غير متوفر",
        "Previous": "السابق",
        "Next": "التالي",
        "Trash This": "نقل للسلة",
        "Remove from Trash": "إزالة من السلة",

        // ── Other Tools (`PlacesSniper`, `HeavyDays`, `AppsAlbums`, `SavedJunk`, `OnThisDay`) ─
        "Scanning photo locations…": "جارٍ فحص مواقع الصور…",
        "No Geotagged Media": "لا توجد وسائط بموقع جغرافي",
        "Photos and videos with GPS location data will appear grouped by city here.": "ستظهر الصور والفيديوهات التي تحتوي على موقع GPS مجمعة حسب المدينة هنا.",
        "Places": "الأماكن",
        "Heavy Days Radar": "رادار الأيام الأثقل",
        "Calculating heaviest days…": "جارٍ حساب الأيام الأثقل…",
        "No Heavy Days Found": "لا توجد أيام ثقيلة",
        "Days sorted by total storage used": "الأيام مرتبة حسب أعلى استهلاك للمساحة",
        "No App Albums Found": "لم يتم العثور على ألبومات تطبيقات",
        "Albums created by WhatsApp, Telegram, Instagram, and other apps will show up here.": "الألبومات التي تنشئها تطبيقات مثل واتساب وتيليجرام وإنستغرام ستظهر هنا.",
        "No Saved Media Found": "لا توجد صور محفوظة",
        "All Caught Up for Today!": "انتهيت من ذكريات اليوم!",
        "No memories found on this date in previous years.": "لا توجد ذكريات مسجلة في هذا التاريخ من السنوات السابقة.",
        "Swipe Memories": "تصفح الذكريات بالسحب",
        "Swipe All Memories": "سحب كل الذكريات",
        "This Day in History": "في مثل هذا اليوم",
        "Memories from Previous Years": "ذكريات من سنوات سابقة",
        "Check Back Tomorrow": "عُد غداً لذكريات جديدة",

        // ── Files Cleaner (`Sources/Tools/FilesCleaner/`) ──────────────────────
        "Clean large PDFs, ZIPs, videos, and Downloads using Swipe Deck or Quick List with native QuickLook.": "نظّف ملفات PDF و ZIP والفيديوهات والتنزيلات الكبيرة عبر السحب أو القائمة السريعة مع المعاينة الفورية.",
        "Add Folder (Downloads, iCloud Drive…)": "إضافة مجلد (التنزيلات، iCloud Drive…)",
        "No Saved Folders": "لا توجد مجلدات محفوظة",
        "Add your Downloads folder or any directory from On My iPhone or iCloud Drive to start cleaning.": "أضف مجلد التنزيلات أو أي مجلد من جهازك أو iCloud Drive لبدء التنظيف.",
        "Saved Folders": "المجلدات المحفوظة",
        "Remove Saved Folder": "إزالة المجلد المحفوظ",
        "Folder Access Error": "خطأ في الوصول للمجلد",
        "Unable to access this folder.": "تعذر الوصول إلى هذا المجلد.",
        "Folder Unavailable": "المجلد غير متوفر",
        "Folder Is Empty": "المجلد فارغ",
        "View Mode": "طريقة العرض",
        "All Files Reviewed!": "تمت مراجعة جميع الملفات!",
        "QuickLook": "معاينة",
        "Preview file in QuickLook": "معاينة الملف",
        "File Trash Queue": "سلة حذف الملفات",
        "File Trash Queue Empty": "سلة حذف الملفات فارغة",
        "Swipe left or tap Trash on any file to queue it for batch deletion.": "اسحب لليسار أو اضغط على أيقونة السلة لنقل أي ملف لقائمة الحذف.",
        "Attempts to move files to Files Recently Deleted first.": "يحاول نقل الملفات إلى «المحذوفة مؤخراً» في تطبيق الملفات أولاً.",
        "Permanent Removal Required": "مطلوب حذف نهائي",
        "Folder": "مجلد",
        "FILE": "ملف",

        // ── Sub-Folders & Segregator (`BucketSegregator`) ──────────────────────
        "Quality": "الجودة",
        "Length": "المدة",
        "Status": "الحالة",
        "Slo-Mo & Time-Lapse": "حركة بطيئة وتصوير سريع",
        "High-speed & sped-up clips": "مقاطع بطيئة ومسرّعة",
        "Largest Ultra-HD videos": "أضخم فيديوهات فائقة الدقة",
        "Ultra-HD videos": "فيديوهات فائقة الدقة",
        "High-res videos": "فيديوهات عالية الدقة",
        "Smooth Full-HD videos": "فيديوهات Full-HD سلسة",
        "Standard Full-HD videos": "فيديوهات Full-HD قياسية",
        "720p & Below": "720p وأقل",
        "Smaller & older videos": "فيديوهات أصغر وأقدم",
        "ProRAW / DNG": "ProRAW / DNG",
        "Full-size camera RAW": "صور RAW كاملة من الكاميرا",
        "PNG / Lossless": "صور PNG غير مضغوطة",
        "Large uncompressed images": "صور كبيرة غير مضغوطة",
        "High-Res (>12 MP)": "دقة عالية (>12 MP)",
        "24 MP & 48 MP photos": "صور بدقة 24 MP و 48 MP",
        "Standard Photos": "الصور القياسية",
        "12 MP & smaller photos": "صور 12 MP وأقل",
        "Huge (>500 MB)": "ضخمة (أكبر من 500 MB)",
        "Largest single videos": "أكبر الفيديوهات حجماً",
        "Large (100–500 MB)": "كبيرة (100–500 MB)",
        "Big clips & recordings": "مقاطع وتسجيلات كبيرة",
        "Medium (25–100 MB)": "متوسطة (25–100 MB)",
        "Everyday videos": "فيديوهات يومية",
        "Small (<25 MB)": "صغيرة (أقل من 25 MB)",
        "Short & iCloud clips": "مقاطع قصيرة أو سحابية",
        "Huge (>15 MB)": "ضخمة (أكبر من 15 MB)",
        "ProRAW & giant photos": "صور ProRAW وصور ضخمة",
        "Large (5–15 MB)": "كبيرة (5–15 MB)",
        "High-res & PNG images": "صور عالية الدقة و PNG",
        "Medium (2–5 MB)": "متوسطة (2–5 MB)",
        "Detailed photos & screenshots": "صور عالية التفاصيل ولقطات شاشة",
        "Small (<2 MB)": "صغيرة (أقل من 2 MB)",
        "Compact images": "صور خفيفة الحجم",
        "Monthly folder": "مجلد شهري",
        "Tap to see months": "اضغط لعرض الأشهر",
        "No date metadata": "بدون بيانات تاريخ",
        "Long (>5 min)": "طويلة (أكثر من 5 دقائق)",
        "Full recordings & movies": "تسجيلات ومقاطع طويلة",
        "Medium (1–5 min)": "متوسطة (1–5 دقائق)",
        "Longer clips": "مقاطع متوسطة الطول",
        "Short (15s–1 min)": "قصيرة (15ث–1 دقيقة)",
        "Everyday clips": "مقاطع يومية قصيرة",
        "Quick (<15s)": "سريعة (أقل من 15ث)",
        "Brief moments": "لقطات سريعة",
        "Optimized by SwipeClean": "مضغوطة مسبقاً عبر SwipeClean",
        "Best to Shrink": "الأفضل للضغط",
        "Biggest space savings available": "أعلى توفير متاح للمساحة",
        "Already swiped through": "تمت مراجعتها بالسحب",
        "Not Reviewed Yet": "لم تُراجع بعد",
        "Remaining to swipe": "متبقية للمراجعة",
        "Photos, videos & screenshots": "الصور والفيديوهات ولقطات الشاشة",
        "Clips & 4K movies": "مقاطع وفيديوهات 4K",
        "Excludes screenshots": "بدون لقطات الشاشة",
        "Captures & receipts": "لقطات الشاشة والإيصالات",
        "Screen captures": "تسجيلات الشاشة",
        "High-speed videos": "فيديوهات عالية السرعة",
        "Sped-up videos": "فيديوهات مسرّعة",
        "Depth-focus videos": "فيديوهات بتركيز عميق",
        "Depth-effect photos": "صور بتأثير العمق",
        "Wide panoramic photos": "صور بانورامية عريضة",
        "Rapid-fire shots": "لقطات متتابعة سريعة",
        "Hearted items": "العناصر المفضلة",
        "Saved & Downloaded": "المحفوظة والمنزّلة",
        "Downloads, memes & saves without camera location": "صور ومنزّلات بدون موقع الكاميرا",
        "Trash Queue Flush": "إفراغ سلة المحذوفات",
        "Manual Trash Delete": "حذف المختار يدوياً",
        "Wave Originals Flush": "حذف أصول الدفعة",
        "Duplicate Cleanup": "تنظيف الصور المكررة",
        "Batch Delete": "حذف دفعي",
        "Shrink Screen Recording": "ضغط تسجيل شاشة",
        "Shrink Screen Recordings": "ضغط تسجيلات الشاشة",
        "Shrink Recordings": "ضغط تسجيلات الشاشة",
        "Shrink Screenshot": "ضغط لقطة شاشة",
        "Shrink Screenshots": "ضغط لقطات الشاشة",
        "Shrink Photo": "ضغط صورة",
        "Shrink Photos & RAW": "ضغط الصور و RAW",
        "Shrink RAW Photos": "ضغط صور RAW",
        "Shrink Files": "ضغط الملفات",
        "Shrinking Complete": "اكتمل الضغط",
        "Monsters (>500 MB)": "ضخمة (أكبر من 500 MB)",
        "Heavy (100–500 MB)": "ثقيلة (100–500 MB)",
        "Compact (<25 MB)": "خفيفة (أقل من 25 MB)",
        "Heavy (5–15 MB)": "كبيرة (5–15 MB)",
        "Light (<2 MB)": "صغيرة (أقل من 2 MB)",

        // ── SweepBot Celebrations (`SweepBotCelebrationOverlay`) ───────────────
        "Awesome Cleanup!": "تنظيف رائع!",
        "Space Reclaimed!": "تم استعادة المساحة!",
        "Great Job!": "أحسنت!",
        "Keep Going": "متابعة",
        "Nice!": "ممتاز!"
    ]
}
