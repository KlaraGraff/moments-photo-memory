import Foundation
import XCTest
@testable import MomentsCore

/// The names a person gives frequent places and the visits they made
/// chapters of their own. Synthetic places only.
final class FrequentPlaceBookTests: XCTestCase {
    private let town = GeoPoint(latitude: 0.4, longitude: 0.5)
    private let elsewhere = GeoPoint(latitude: 1.6, longitude: -0.8)

    func testANameStaysWithThePlaceWhileItsMiddleMovesALittle() {
        var book = FrequentPlaceBook()
        book.setLabel("  Grandma's  ", near: town, radiusMeters: 25_000)
        let moved = GeoPoint(latitude: 0.45, longitude: 0.52)

        XCTAssertEqual(book.label(near: moved, radiusMeters: 25_000), "Grandma's")
        XCTAssertNil(book.label(near: elsewhere, radiusMeters: 25_000))
    }

    func testANewNameReplacesTheOldOneAndAnEmptyNameRemovesIt() {
        var book = FrequentPlaceBook()
        book.setLabel("Lake house", near: town, radiusMeters: 25_000)
        book.setLabel("Cabin", near: GeoPoint(latitude: 0.41, longitude: 0.5), radiusMeters: 25_000)

        XCTAssertEqual(book.labels.count, 1)
        XCTAssertEqual(book.label(near: town, radiusMeters: 25_000), "Cabin")

        book.setLabel("   ", near: town, radiusMeters: 25_000)
        XCTAssertTrue(book.labels.isEmpty)
    }

    func testTheBookSurvivesBeingStored() {
        var book = FrequentPlaceBook(ownChapters: ["trip-1"])
        book.setLabel("Grandma's", near: town, radiusMeters: 25_000)

        XCTAssertEqual(FrequentPlaceBook.decode(book.encoded()), book)
        XCTAssertEqual(FrequentPlaceBook.decode(nil), FrequentPlaceBook())
        XCTAssertEqual(FrequentPlaceBook.decode("not a book"), FrequentPlaceBook())
    }
}
