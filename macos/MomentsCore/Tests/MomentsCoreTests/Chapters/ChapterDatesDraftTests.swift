import Foundation
import XCTest
@testable import MomentsCore

/// What the chapter date editor opens on and when Apply has anything to do.
/// All dates are made up.
final class ChapterDatesDraftTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// "Today" in these tests, far from every chapter's days.
    private var today: Date { date(2026, 12, 5, 15, 30) }

    func testOpensOnTheChaptersOwnDaysNotToday() {
        let draft = ChapterDatesDraft.opening(
            start: date(2024, 1, 1, 9, 12),
            end: date(2024, 1, 5, 17, 40),
            photoDates: [date(2024, 1, 2, 10), date(2024, 1, 4, 11)],
            today: today,
            calendar: calendar
        )
        XCTAssertEqual(draft.start, date(2024, 1, 1))
        XCTAssertEqual(draft.end, date(2024, 1, 5))
    }

    func testWithoutOwnDatesOpensOnTheFirstAndLastPhotosDays() {
        let photos: [Date] = [date(2000, 1, 3, 22, 10), date(2000, 1, 1, 8), date(2000, 1, 7, 23, 59)]
        let draft = ChapterDatesDraft.opening(start: nil, end: nil, photoDates: photos, today: today, calendar: calendar)
        XCTAssertEqual(draft.start, date(2000, 1, 1))
        XCTAssertEqual(draft.end, date(2000, 1, 7))
    }

    func testOnlyAStartKeepsTheLastPhotosDayAsTheEnd() {
        let draft = ChapterDatesDraft.opening(
            start: date(2024, 3, 1, 6),
            end: nil,
            photoDates: [date(2024, 3, 2, 12), date(2024, 3, 9, 18)],
            today: today,
            calendar: calendar
        )
        XCTAssertEqual(draft.start, date(2024, 3, 1))
        XCTAssertEqual(draft.end, date(2024, 3, 9))
    }

    /// An empty chapter with no dates has nothing else to show.
    func testNothingToGoOnOpensOnToday() {
        let draft = ChapterDatesDraft.opening(start: nil, end: nil, photoDates: [], today: today, calendar: calendar)
        XCTAssertEqual(draft.start, date(2026, 12, 5))
        XCTAssertEqual(draft.end, date(2026, 12, 5))
    }

    /// A stored end before the start (an old edit) still opens in order.
    func testAnEndBeforeTheStartOpensInOrder() {
        let draft = ChapterDatesDraft.opening(start: date(2024, 5, 9), end: date(2024, 5, 2), photoDates: [], today: today, calendar: calendar)
        XCTAssertEqual(draft.start, date(2024, 5, 2))
        XCTAssertEqual(draft.end, date(2024, 5, 9))
    }

    func testTheSameDaysAtOtherTimesAreNoChange() {
        let draft = ChapterDatesDraft.opening(start: date(2024, 1, 1, 9), end: date(2024, 1, 5, 17), photoDates: [], today: today, calendar: calendar)
        XCTAssertFalse(draft.differs(start: draft.start, end: draft.end, calendar: calendar))
        XCTAssertFalse(draft.differs(start: date(2024, 1, 1, 23, 59), end: date(2024, 1, 5, 0, 1), calendar: calendar))
    }

    func testAnotherStartOrEndDayIsAChange() {
        let draft = ChapterDatesDraft(start: date(2024, 1, 1), end: date(2024, 1, 5), calendar: calendar)
        XCTAssertTrue(draft.differs(start: date(2024, 1, 2), end: date(2024, 1, 5), calendar: calendar))
        XCTAssertTrue(draft.differs(start: date(2024, 1, 1), end: date(2024, 1, 6), calendar: calendar))
        XCTAssertTrue(draft.differs(start: date(2024, 1, 1), end: today, calendar: calendar))
    }

    /// Apply uses the start for an end picked before it, so that is what
    /// counts: a one-day chapter whose end was pulled before its start has
    /// not changed.
    func testAnEndBeforeTheStartCountsAsTheStartsDay() {
        let draft = ChapterDatesDraft(start: date(2024, 1, 3), end: date(2024, 1, 3), calendar: calendar)
        XCTAssertFalse(draft.differs(start: date(2024, 1, 3), end: date(2024, 1, 1), calendar: calendar))
        let longer = ChapterDatesDraft(start: date(2024, 1, 3), end: date(2024, 1, 5), calendar: calendar)
        XCTAssertTrue(longer.differs(start: date(2024, 1, 3), end: date(2024, 1, 1), calendar: calendar))
    }
}
