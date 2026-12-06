import Foundation
import XCTest
@testable import MomentsCore

final class PhotosEditFollowingTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_767_225_600)
    private let spot = GeoPoint(latitude: 0.1, longitude: 0.2)

    private func stored(time: Bool = false, place: Bool = false) -> PhotosEditFollowing.Stored {
        PhotosEditFollowing.Stored(captureDate: date, location: spot, timeSetByHand: time, placeSetByHand: place)
    }

    func testAnEditThatChangesNeitherTimeNorPlaceIsNotFollowed() {
        // A crop, a filter or Photos' own analysis: same time, same spot.
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(), creationDate: date.addingTimeInterval(0.4), location: GeoPoint(latitude: 0.10001, longitude: 0.2)), [])
    }

    func testANewTimeAndANewPlaceAreFollowed() {
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(), creationDate: date.addingTimeInterval(3_600), location: spot), [.time])
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(), creationDate: date, location: GeoPoint(latitude: 0.2, longitude: 0.2)), [.place])
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(), creationDate: date.addingTimeInterval(-86_400), location: nil), [.time, .place])
    }

    func testAPlaceAddedInPhotosIsFollowed() {
        let unplaced = PhotosEditFollowing.Stored(captureDate: date, location: nil, timeSetByHand: false, placeSetByHand: false)
        XCTAssertEqual(PhotosEditFollowing.changes(stored: unplaced, creationDate: date, location: spot), [.place])
        XCTAssertEqual(PhotosEditFollowing.changes(stored: unplaced, creationDate: date, location: nil), [])
    }

    func testWhatWasSetByHandInMomentsWins() {
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(time: true), creationDate: date.addingTimeInterval(3_600), location: spot), [])
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(place: true), creationDate: date, location: nil), [])
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(time: true), creationDate: date.addingTimeInterval(3_600), location: nil), [.place])
    }

    func testAPhotoWithoutADateInPhotosKeepsItsTime() {
        XCTAssertEqual(PhotosEditFollowing.changes(stored: stored(), creationDate: nil, location: spot), [])
    }
}
