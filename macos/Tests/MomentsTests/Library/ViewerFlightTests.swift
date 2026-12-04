import AppKit
import XCTest
@testable import Moments

@MainActor
final class ViewerFlightTests: XCTestCase {
    private let window = CGRect(x: 0, y: 0, width: 1200, height: 800)
    private let cell = CGRect(x: 300, y: 200, width: 160, height: 120)
    private let photo = CGRect(x: 100, y: 80, width: 700, height: 520)
    private let viewer = UUID()

    private func makeFlight(thumbnail: Bool = true) -> ViewerFlight {
        let flight = ViewerFlight()
        flight.bounds = window
        let image = NSImage(size: NSSize(width: 4, height: 3))
        flight.thumbnail = { _ in thumbnail ? image : nil }
        return flight
    }

    func testOpensFromTheCellAndLandsInTheViewer() throws {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        let shot: ViewerFlight.Shot = try XCTUnwrap(flight.shot)
        XCTAssertEqual(shot.from, cell)
        XCTAssertNil(shot.to)
        XCTAssertTrue(flight.hidesViewerPhoto)

        flight.photoMoved(photo, by: viewer)
        XCTAssertEqual(flight.shot?.to, photo)
        flight.land(shot.id, closing: false)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }

    func testTheViewerMayLayOutBeforeTheOpenIsAnnounced() {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.photoMoved(photo, by: viewer)
        flight.open("a", reduceMotion: false)
        XCTAssertEqual(flight.shot?.to, photo)
    }

    func testAClosedViewerFadingOutIsNotTheNextTarget() {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        flight.photoMoved(photo, by: viewer)
        flight.close("a", into: "a", by: viewer, image: nil, reduceMotion: true, isZoomed: false)
        flight.viewerClosed()
        // The old card, scaling as it fades, still reports its photo.
        flight.photoMoved(CGRect(x: 0, y: 0, width: 10, height: 10), by: viewer)
        flight.open("a", reduceMotion: false)
        XCTAssertNil(flight.shot?.to, "A report from a closed viewer was kept")
        let next = UUID()
        flight.photoMoved(photo, by: next)
        XCTAssertEqual(flight.shot?.to, photo)
    }

    func testANewPositionTurnsTheFlightBeforeItLands() {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        flight.photoMoved(photo, by: viewer)
        let settled = photo.offsetBy(dx: 4, dy: 3)
        flight.photoMoved(settled, by: viewer)
        XCTAssertEqual(flight.shot?.to, settled)
    }

    func testACellThatReportsLateStillFlies() {
        let flight = makeFlight()
        flight.gridAppeared()
        flight.open("a", reduceMotion: false)
        XCTAssertNil(flight.shot)
        XCTAssertTrue(flight.hidesViewerPhoto, "The photo showed before the cell could answer")
        flight.setCell("a", frame: cell)
        XCTAssertEqual(flight.shot?.from, cell)
    }

    func testOpeningFromAScreenWithoutMarkedCellsShowsThePhotoAtOnce() {
        let flight = makeFlight()
        flight.open("a", reduceMotion: false)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto, "The photo waited for a cell no screen will report")
    }

    func testReduceMotionFades() {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: true)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
        flight.photoMoved(photo, by: viewer)
        flight.close("a", into: "a", by: viewer, image: nil, reduceMotion: true, isZoomed: false)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }

    func testWithoutAThumbnailNothingFliesAndThePhotoShows() {
        let flight = makeFlight(thumbnail: false)
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }

    func testAnOffScreenCellFades() {
        let flight = makeFlight()
        flight.setCell("a", frame: CGRect(x: 300, y: 3000, width: 160, height: 120))
        flight.open("a", reduceMotion: false)
        flight.photoMoved(photo, by: viewer)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }

    func testClosingFliesBackIntoTheCell() throws {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        flight.photoMoved(photo, by: viewer)
        flight.land(try XCTUnwrap(flight.shot).id, closing: false)

        flight.close("a", into: "a", by: viewer, image: nil, reduceMotion: false, isZoomed: false)
        let back: ViewerFlight.Shot = try XCTUnwrap(flight.shot)
        XCTAssertTrue(back.isClosing)
        XCTAssertEqual(back.from, photo)
        XCTAssertEqual(back.to, cell)
        // The window's own close notice does not cut the flight short.
        flight.viewerClosed()
        XCTAssertEqual(flight.shot, back)
        flight.land(back.id, closing: true)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }

    func testClosingWhileOpeningTurnsRoundMidAir() throws {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        flight.photoMoved(photo, by: viewer)
        let opening: ViewerFlight.Shot = try XCTUnwrap(flight.shot)
        flight.close("a", into: "a", by: viewer, image: nil, reduceMotion: false, isZoomed: false)
        let turned: ViewerFlight.Shot = try XCTUnwrap(flight.shot)
        XCTAssertEqual(turned.id, opening.id, "A new photo replaced the one in the air")
        XCTAssertTrue(turned.isClosing)
        XCTAssertEqual(turned.to, cell)
        // The opening animation's end no longer counts.
        flight.land(opening.id, closing: false)
        XCTAssertNotNil(flight.shot)
    }

    func testAZoomedInPhotoFades() throws {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        flight.photoMoved(photo, by: viewer)
        flight.land(try XCTUnwrap(flight.shot).id, closing: false)
        flight.close("a", into: "a", by: viewer, image: nil, reduceMotion: false, isZoomed: true)
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }

    func testClosingByAnotherRouteEndsAnOpening() {
        let flight = makeFlight()
        flight.setCell("a", frame: cell)
        flight.open("a", reduceMotion: false)
        flight.viewerClosed()
        XCTAssertNil(flight.shot)
        XCTAssertFalse(flight.hidesViewerPhoto)
    }
}
