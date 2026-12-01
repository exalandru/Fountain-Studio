import Foundation

/// The one relative-date wording of the app (mockup: "edited just now", "2 h ago", "yesterday", "last week", "3 days
/// ago", then the month name: "October"). Used by the project popover and the Welcome.
///
/// Foundation has no unit style that gives all of these in English: `.abbreviated` writes "2h ago" / "last wk.",
/// `.short` "2 hr. ago", `.full` "2 hours ago" / "3 days ago" / "last week" (RelativeDatesTests records them). So under a
/// day the wording is the app's own localized string ("2 h ago", "il y a 2 h"), from a day to four weeks it is
/// `RelativeDateTimeFormatter` with `.full` and `.named` (yesterday, 3 days ago, last week, 3 weeks ago; whatever
/// Foundation gives in the other languages), and older than four weeks it is the month.
public enum RelativeDates {
    /// Beyond this many days the month is named instead.
    static let monthAfterDays = 28

    public static func text(for date: Date, now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current) -> String {
        let age = now.timeIntervalSince(date)
        if abs(age) < 60 { return Loc.string("project.popover.justNow") }
        if age >= 60 && age < 3_600 { return Loc.format("date.minutesAgo", Int(age / 60)) }
        if age >= 3_600 && age < 86_400 { return Loc.format("date.hoursAgo", Int(age / 3_600)) }
        if age > Double(monthAfterDays) * 86_400 { return monthName(date, now: now, locale: locale, calendar: calendar) }
        return formatter(locale: locale).localizedString(for: date, relativeTo: now)
    }

    static func formatter(locale: Locale) -> RelativeDateTimeFormatter {
        let f = RelativeDateTimeFormatter()
        f.locale = locale
        f.unitsStyle = .full
        f.dateTimeStyle = .named
        return f
    }

    /// "October", plus the year when it is not the current one ("October 2025"). The stand-alone month (`LLLL`).
    static func monthName(_ date: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.calendar = calendar
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        f.dateFormat = DateFormatter.dateFormat(fromTemplate: sameYear ? "LLLL" : "LLLL y", options: 0, locale: locale)
        return f.string(from: date)
    }
}
