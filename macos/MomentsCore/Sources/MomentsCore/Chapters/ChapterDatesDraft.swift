import Foundation

/// The days a chapter's date editor opens on, and whether what the person
/// picked is any different. The editor shows whole days, so both ends are
/// kept as midnights and compared by day: opening and closing it, or
/// pressing Apply without touching a date, must never change the chapter.
public struct ChapterDatesDraft: Equatable, Sendable {
    /// Midnight of the first day.
    public let start: Date
    /// Midnight of the last day; never before `start`.
    public let end: Date

    public init(start: Date, end: Date, calendar: Calendar) {
        self.start = calendar.startOfDay(for: min(start, end))
        self.end = calendar.startOfDay(for: max(start, end))
    }

    /// The chapter's own start and end where it has them, otherwise the
    /// days of its first and last photo. A chapter with neither opens on
    /// `today`, the only day there is to show.
    public static func opening(
        start: Date?,
        end: Date?,
        photoDates: [Date],
        today: Date,
        calendar: Calendar
    ) -> ChapterDatesDraft {
        let first: Date = start ?? photoDates.min() ?? today
        let last: Date = end ?? photoDates.max() ?? first
        return ChapterDatesDraft(start: first, end: last, calendar: calendar)
    }

    /// True when `start`…`end` begins or ends on another day than the
    /// editor opened on. An end before the start counts as the start's day,
    /// as Apply uses it.
    public func differs(start: Date, end: Date, calendar: Calendar) -> Bool {
        !calendar.isDate(start, inSameDayAs: self.start)
            || !calendar.isDate(max(start, end), inSameDayAs: self.end)
    }
}
