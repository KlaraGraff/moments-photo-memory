import AppKit
import XCTest

/// The real-Mac checklists of #209, #210, #212 and #215, walked on the hosted
/// Mac with synthetic files (teammate/mac-checklist only; not for main).
/// Tests whose names end in 1 leave a store behind; the workflow then ejects
/// a disk image, moves or deletes a folder, and the matching test ending in 2
/// opens the same store. Screenshots named *-evidence are printed and kept.
final class MomentsMacChecklistUITests: XCTestCase {
    private let timeout: TimeInterval = 30

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: Environment

    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    private func fixtures() throws -> URL {
        guard let path = environment["MOMENTS_CHECKLIST_FIXTURES"], path.hasPrefix("/") else {
            throw XCTSkip("MOMENTS_CHECKLIST_FIXTURES was not supplied")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Where the tests write: the UI test runner is sandboxed, so only its
    /// own temporary folder is writable. The workflow's own folders are only
    /// read here, or chosen in Moments' open panel.
    private func work() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moments-checklist", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The workflow's folder, which only Moments' panels and reads use.
    private func shared() throws -> URL {
        guard let path = environment["MOMENTS_CHECKLIST_WORK"], path.hasPrefix("/") else {
            throw XCTSkip("MOMENTS_CHECKLIST_WORK was not supplied")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// A store that survives between the two halves of a check.
    private func keptStore(_ name: String) throws -> URL {
        let url = try work().appendingPathComponent("store-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func freshStore() throws -> URL {
        let url = try work().appendingPathComponent("store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: #210 Folder import

    /// #210 item 1: a folder dragged from Finder imports; then two loose
    /// photos from another folder add only those two.
    func test210a_DragAFolderAndTwoLoosePhotosFromFinder() throws {
        let fixtures = try fixtures()
        let app = launch(store: try freshStore(), extra: ["-MomentsUITestSmallWindow"])
        XCTAssertEqual(photoCount(in: app), 0, "The store must start empty")

        let dragParent = fixtures.appendingPathComponent("drag", isDirectory: true)
        let finder = try openInFinder(dragParent)
        let folderItem = try finderItem(named: "Synthetic Drag Folder", in: finder)
        let before = finishedImports(in: app)
        let target = dropPoint(in: app, avoiding: finder)
        startScreenRecording(name: "210-1a-dragging-folder", delay: 1.2)
        folderItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 2.5)
        waitForImport(in: app, after: before)
        attachRecording(named: "210-1a-dragging-folder")
        app.activate()
        XCTAssertEqual(photoCount(in: app), 2, "Dropping the folder did not import its two photos")
        capture(app, named: "210-1b-folder-dropped-evidence")

        // Two of the four loose photos, selected together and dragged.
        let loose = dragParent.appendingPathComponent("Loose", isDirectory: true)
        let looseWindow = try openInFinder(loose)
        let first = try finderItem(named: "loose1.jpg", in: looseWindow)
        let second = try finderItem(named: "loose2.jpg", in: looseWindow)
        first.click()
        XCUIElement.perform(withKeyModifiers: .command) { second.click() }
        let beforeLoose = finishedImports(in: app)
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: dropPoint(in: app, avoiding: looseWindow), withVelocity: .slow, thenHoldForDuration: 1.0)
        waitForImport(in: app, after: beforeLoose)
        app.activate()
        XCTAssertEqual(photoCount(in: app), 4, "Dropping two loose photos did not add exactly those two")
        capture(app, named: "210-1c-two-loose-photos-dropped-evidence")
        closeFinderWindows()
    }

    /// #210 item 2: HEIC, WebP, GIF, TIFF and a RAW+JPEG pair each show once,
    /// the pair as one photo; a RAW on its own is kept.
    func test210b_NewFormatsAndARawPairEachShowOnce() throws {
        let folder = try fixtures().appendingPathComponent("formats/Synthetic Formats", isDirectory: true)
        let names = (try FileManager.default.contentsOfDirectory(atPath: folder.path)).sorted()
        let note = XCTAttachment(string: "Files in the folder:\n" + names.joined(separator: "\n"))
        note.name = "210-2-files"
        note.lifetime = .keepAlways
        add(note)
        print("CHECKLIST 210-2 files: \(names.joined(separator: ", "))")
        // Every file is one photo, except that the DNG beside pair.jpg goes with it.
        let expected = names.filter { $0 != "pair.dng" }.count
        let app = launch(store: try freshStore(), extra: [])
        try importFolder(folder, in: app)
        let count = photoCount(in: app)
        print("CHECKLIST 210-2 expected \(expected) photos, the Library shows \(count)")
        capture(app, named: "210-2-formats-imported-evidence")
        XCTAssertEqual(count, expected, "Expected one photo per file with the RAW+JPEG pair as one (files: \(names))")
    }

    /// #210 items 3 and 4, first half: two folders imported from a mounted
    /// disk image (an external drive for macOS).
    func test210c1_ImportTwoFoldersFromADrive() throws {
        let volume = URL(fileURLWithPath: environment["MOMENTS_CHECKLIST_VOLUME"] ?? "/Volumes/MomentsChecklistDrive")
        XCTAssertTrue(FileManager.default.fileExists(atPath: volume.path), "The disk image is not mounted at \(volume.path)")
        let app = launch(store: try keptStore("drive"), extra: [])
        try importFolder(volume.appendingPathComponent("Synthetic Trip A"), in: app)
        try importFolder(volume.appendingPathComponent("Synthetic Trip B"), in: app)
        XCTAssertEqual(photoCount(in: app), 5)
        capture(app, named: "210-3a-imported-from-the-drive-evidence")
        app.terminate()
    }

    /// #210 items 3 and 4, second half: with the drive ejected both folders
    /// are missing; a closed note stays closed after relaunch; Find Folder…
    /// on a copy on the internal disk relinks the photos without duplicates.
    func test210c2_MissingDriveFoldersShowCloseAndFind() throws {
        let store = try keptStore("drive")
        let copy = try shared().appendingPathComponent("internal/Synthetic Trip A", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "The internal copy of Trip A is missing")
        var app = launch(store: store, extra: [])
        let notes = app.descendants(matching: .any).matching(identifier: "import.missingFolder")
        let started = Date()
        let shown = notes.firstMatch.waitForExistence(timeout: 120)
        print("CHECKLIST 210-3 notes shown \(shown) after \(Int(Date().timeIntervalSince(started))) s; volumes: \((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [])")
        if !shown { capture(app, named: "210-3x-no-note-evidence") }
        XCTAssertTrue(shown, "No missing-folder note after the drive was ejected")
        waitUntil(timeout: 10) { notes.count >= 2 }
        XCTAssertEqual(notes.count, 2, "Expected a note for each of the two folders")
        let labels = notes.allElementsBoundByIndex.map { describe($0) }
        print("CHECKLIST 210-3 notes: \(labels)")
        capture(app, named: "210-3b-drive-ejected-two-notes-evidence")

        // The original is gone: the viewer has only the thumbnail.
        openFirstPhotoZoomed(in: app, named: "210-4a-viewer-while-the-drive-is-ejected-evidence")

        // Close Trip B's note; it stays closed after relaunch.
        let tripB = notes.allElementsBoundByIndex.first { describe($0).contains("Trip B") }
        XCTAssertNotNil(tripB, "No note names Trip B: \(labels)")
        tripB?.descendants(matching: .any).matching(identifier: "import.missingFolder.close").firstMatch.click()
        waitUntil(timeout: 5) { notes.count == 1 }
        app.terminate()
        app = launch(store: store, extra: [])
        XCTAssertTrue(notes.firstMatch.waitForExistence(timeout: timeout), "Trip A's note went too")
        waitUntil(timeout: 5) { false }
        XCTAssertEqual(notes.count, 1, "Trip B's closed note came back: \(notes.allElementsBoundByIndex.map { describe($0) })")
        XCTAssertTrue(describe(notes.firstMatch).contains("Trip A"))
        capture(app, named: "210-3c-closed-note-stays-closed-evidence")

        // Find Folder… on the copy.
        let countBefore = photoCount(in: app)
        let before = finishedImports(in: app)
        notes.firstMatch.descendants(matching: .any).matching(identifier: "import.missingFolder.locate").firstMatch.click()
        try choose(copy, inPanelOf: app, button: "Open")
        waitForImport(in: app, after: before)
        XCTAssertEqual(photoCount(in: app), countBefore, "Find Folder… added photos twice")
        XCTAssertFalse(notes.firstMatch.exists, "The note stayed after Find Folder…")
        capture(app, named: "210-4b-after-find-folder-evidence")
        openFirstPhotoZoomed(in: app, named: "210-4c-viewer-after-find-folder-evidence")

        app.terminate()
        app = launch(store: store, extra: [])
        _ = photoCount(in: app)
        XCTAssertFalse(notes.firstMatch.waitForExistence(timeout: 5), "A note came back after Find Folder…")
        capture(app, named: "210-4d-relaunched-no-notes-evidence")
    }

    /// #210 item 5, first half: a folder on the internal disk.
    func test210d1_ImportAFolderThatWillMove() throws {
        let folder = try shared().appendingPathComponent("move-before/Synthetic Moving Trip", isDirectory: true)
        let app = launch(store: try keptStore("move"), extra: [])
        try importFolder(folder, in: app)
        XCTAssertEqual(photoCount(in: app), 2)
        app.terminate()
    }

    /// #210 item 5, second half: moved on the same disk, it is followed.
    func test210d2_AMovedFolderIsFollowedQuietly() throws {
        let app = launch(store: try keptStore("move"), extra: [])
        XCTAssertEqual(photoCount(in: app), 2)
        let note = app.descendants(matching: .any).matching(identifier: "import.missingFolder").firstMatch
        XCTAssertFalse(note.waitForExistence(timeout: 8), "A moved folder shows as missing: \(describe(note))")
        capture(app, named: "210-5a-moved-folder-no-note-evidence")
        openFirstPhotoZoomed(in: app, named: "210-5b-moved-folder-photo-opens-evidence")
    }

    /// #210 item 6, first half: a folder that the workflow then deletes.
    func test210e1_ImportAFolderThatWillBeDeleted() throws {
        let folder = try shared().appendingPathComponent("gone/Synthetic Gone Trip", isDirectory: true)
        let app = launch(store: try keptStore("small"), extra: [])
        try importFolder(folder, in: app)
        app.terminate()
    }

    /// #210 item 6: at 900×600, a missing-folder note, then an import running.
    func test210e2_SmallWindowStatusBarWithAMissingFolderAndAnImport() throws {
        let big = try fixtures().appendingPathComponent("big/Synthetic Big Trip", isDirectory: true)
        let app = launch(store: try keptStore("small"), extra: ["-MomentsUITestSmallWindow"])
        let note = app.descendants(matching: .any).matching(identifier: "import.missingFolder").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: timeout), "No note for the deleted folder")
        capture(app, named: "210-6a-small-window-missing-note-evidence")
        let before = finishedImports(in: app)
        guard openImportPanel(big, in: app) else { return XCTFail("The import panel did not open") }
        let progress = element(in: app, identifier: "import.progress.indicator")
        if progress.waitForExistence(timeout: 10) {
            let noteShown = note.exists
            capture(app, named: "210-6b-small-window-import-running-evidence")
            print("CHECKLIST 210-6 while importing, missing-folder note shown: \(noteShown); still importing after the screenshot: \(progress.exists)")
        } else {
            print("CHECKLIST 210-6 the import ended before its progress row could be seen")
        }
        waitForImport(in: app, after: before, timeout: 300)
        capture(app, named: "210-6c-small-window-after-import-evidence")
    }

    // MARK: #212 Saving and About

    /// #212 item 1: Settings › About shows the version, and Show in Finder
    /// selects the library in Finder.
    func test212a_AboutShowsTheVersionAndShowInFinderSelectsTheLibrary() throws {
        let store = try freshStore()
        let app = launch(store: store, extra: [])
        let version = openAbout(in: app)
        let text = (version.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? version.label
        print("CHECKLIST 212-1 version text: \(text)")
        XCTAssertTrue(text.hasPrefix("Version "), "Unexpected version text: \(text)")
        captureWindow(containing: "settings.about-version", in: app, named: "212-1a-settings-about-evidence")
        let show = element(in: app, identifier: "settings.about-show-library")
        bringIntoView(show, in: app)
        show.click()
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        XCTAssertTrue(finder.wait(for: .runningForeground, timeout: timeout), "Finder did not come forward")
        let selected = finder.descendants(matching: .any)
            .matching(NSPredicate(format: "(value == %@ OR label == %@ OR title == %@)", "Moments.store", "Moments.store", "Moments.store"))
            .firstMatch
        let found = selected.waitForExistence(timeout: timeout)
        captureScreen(named: "212-1b-show-in-finder-evidence")
        XCTAssertTrue(found, "Finder shows no Moments.store")
        let window = finder.windows.firstMatch
        print("CHECKLIST 212-1 Finder window: \(window.title) selected: \(selected.isSelected)")
        XCTAssertEqual(window.title, store.lastPathComponent, "Finder opened another folder")
        closeFinderWindows()
    }

    /// #212 item 2: the diagnostics file has no memories, names, places or
    /// paths, even after a failed save of a memory with marker text.
    func test212b_ExportedDiagnosticsHoldNothingPersonal() throws {
        let out = try work().appendingPathComponent("diagnostics-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = launch(store: nil, extra: ["-MomentsUITestPeople", "-MomentsUITestFailSaveIn", "LibraryView.swift"])
        // A failed save, so the file has an error to report.
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo.")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: timeout))
        let memory = element(in: app, identifier: "library.memory.\(photo.identifier.dropFirst("library.photo.".count))")
        XCTAssertTrue(memory.waitForExistence(timeout: timeout))
        memory.click()
        memory.typeText("Zebra marker memory")
        XCTAssertTrue(element(in: app, identifier: "save.problem").waitForExistence(timeout: timeout), "The injected failed save showed nothing")

        _ = openAbout(in: app)
        let export = element(in: app, identifier: "settings.about-export-diagnostics")
        bringIntoView(export, in: app)
        export.click()
        let panel = app.sheets.firstMatch.exists ? app.sheets.firstMatch : app.dialogs.firstMatch
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: timeout) || app.sheets.firstMatch.exists, "No save panel")
        _ = panel
        app.typeKey("g", modifierFlags: [.command, .shift])
        let go = app.sheets.firstMatch.textFields.firstMatch
        XCTAssertTrue(go.waitForExistence(timeout: timeout), "Go to folder did not open")
        go.typeKey("a", modifierFlags: .command)
        go.typeText(out.path)
        go.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        captureScreen(named: "212-2a-save-panel")
        let save = app.dialogs.firstMatch.buttons["Save"]
        if save.waitForExistence(timeout: 5) { save.click() } else { app.typeKey(.return, modifierFlags: []) }

        let file = out.appendingPathComponent("Moments Diagnostics.txt")
        waitUntil(timeout: 15) { FileManager.default.fileExists(atPath: file.path) }
        let text = try String(contentsOf: file, encoding: .utf8)
        let attachment = XCTAttachment(string: text)
        attachment.name = "212-2-diagnostics-file"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("CHECKLIST 212-2 DIAGNOSTICS-BEGIN\n\(text)\nCHECKLIST 212-2 DIAGNOSTICS-END")
        var markers = ["Zebra", "marker memory", "/Users/", NSUserName(), out.path]
        markers += try sampleDataStrings()
        let found = markers.filter { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) }
        XCTAssertTrue(found.isEmpty, "The diagnostics file holds personal text: \(found)")
        XCTAssertTrue(text.contains("photos"), "The file has no counts")
    }

    /// #212 item 3: quitting with everything saved asks nothing.
    func test212c_QuitWithNothingUnsavedDoesNotAsk() throws {
        let app = launch(store: try freshStore(), extra: [])
        _ = photoCount(in: app)
        app.typeKey("q", modifierFlags: .command)
        let quit = app.wait(for: .notRunning, timeout: 15)
        captureScreen(named: "212-3-after-command-q-evidence")
        XCTAssertTrue(quit, "Moments did not quit; it may be asking: \(app.state.rawValue)")
    }

    // MARK: #215 Library

    /// #215 item 3: writing a memory in the Library moves no photo and the
    /// window does not flash (FlashProbe records every key press).
    func test215c_WritingAMemoryKeepsTheGridStill() throws {
        let folder = try work().appendingPathComponent("flash-memory", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let app = launch(store: nil, extra: ["-MomentsUITestStressLibrary", "3000", "-MomentsUITestFlashDir", folder.path])
        let photos = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo."))
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 60))
        // The stress library is still being added at first, which moves the
        // grid; wait until the count holds still.
        var last = -2
        var steady = 0
        let deadline = Date().addingTimeInterval(240)
        while steady < 3, Date() < deadline {
            let count = photoCount(in: app)
            steady = count == last && count > 0 ? steady + 1 : 0
            last = count
            Thread.sleep(forTimeInterval: 2)
        }
        print("CHECKLIST 215-3 library holds \(last) photos")
        let target = photos.element(boundBy: 1)
        let memory = element(in: app, identifier: "library.memory.\(target.identifier.dropFirst("library.photo.".count))")
        // A large library opens with small tiles, which have no memory line.
        let zoomIn = element(in: app, identifier: "library.zoom-in")
        var steps = 0
        while !memory.waitForExistence(timeout: 2), steps < 6, zoomIn.exists {
            zoomIn.click()
            steps += 1
            Thread.sleep(forTimeInterval: 1.5)
        }
        print("CHECKLIST 215-3 zoomed in \(steps) steps")
        XCTAssertTrue(memory.waitForExistence(timeout: timeout))
        // The first photos on screen, by identifier: the grid is lazy, so
        // the same elements are looked up again rather than by position.
        let watched = (0..<12).compactMap { index -> String? in
            let photo = photos.element(boundBy: index)
            return photo.exists ? photo.identifier : nil
        }
        func frames() -> [String: CGRect] {
            var result: [String: CGRect] = [:]
            for id in watched {
                let photo = self.element(in: app, identifier: id)
                if photo.exists { result[id] = photo.frame }
            }
            return result
        }
        let before = frames()
        capture(app, named: "215-3a-before-writing-evidence")
        // A short memory fits on the line, so any movement is the grid itself.
        memory.click()
        memory.typeText("Synthetic memory")
        memory.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 4)
        guard photos.firstMatch.waitForExistence(timeout: 10) else {
            capture(app, named: "215-3b-after-writing-evidence")
            XCTFail("After writing, the Library shows no photos")
            return
        }
        let after = frames()
        capture(app, named: "215-3b-after-writing-evidence")
        let moved = before.filter { id, frame in after[id].map { abs($0.minY - frame.minY) > 1 || abs($0.minX - frame.minX) > 1 } ?? true }
        print("CHECKLIST 215-3 photos that moved or went: \(moved.keys.sorted())")
        let report = (try? String(contentsOf: folder.appendingPathComponent("report.txt"), encoding: .utf8)) ?? "no flash report"
        let note = XCTAttachment(string: report)
        note.name = "215-3-flash-report"
        note.lifetime = .keepAlways
        add(note)
        print("CHECKLIST 215-3 FLASH-REPORT-BEGIN\n\(report)\nCHECKLIST 215-3 FLASH-REPORT-END")
        XCTAssertTrue(moved.isEmpty, "Photos moved after writing a memory: \(moved.keys.sorted())")
        XCTAssertTrue(report.hasPrefix("capture available: true"), "The flash probe could not capture")
        XCTAssertFalse(report.contains("FLASH"), "The window flashed while writing a memory")

        // For the record: a memory too long for one line makes its tile taller.
        let second = photos.element(boundBy: 2)
        let secondID = String(second.identifier.dropFirst("library.photo.".count))
        let longMemory = element(in: app, identifier: "library.memory.\(secondID)")
        guard longMemory.waitForExistence(timeout: 5) else { return }
        let beforeLong = frames()
        longMemory.click()
        longMemory.typeText("A longer synthetic memory that does not fit on one line")
        longMemory.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 4)
        let afterLong = frames()
        let shifted = beforeLong.compactMap { id, frame -> String? in
            guard let now = afterLong[id], abs(now.minY - frame.minY) > 1 || abs(now.minX - frame.minX) > 1 else { return nil }
            return "\(id.suffix(6)) \(Int(now.minY - frame.minY))pt"
        }
        print("CHECKLIST 215-3 long memory: \(shifted.count) of \(beforeLong.count) watched photos shifted: \(shifted.sorted())")
        capture(app, named: "215-3c-long-memory-evidence")
        let tile = element(in: app, identifier: "library.memory.\(secondID)")
        if tile.exists {
            let shot = XCTAttachment(screenshot: tile.screenshot())
            shot.name = "215-3d-long-memory-field-evidence"
            shot.lifetime = .keepAlways
            add(shot)
            print("CHECKLIST 215-3 long memory field: \(String(describing: tile.value ?? "")) frame \(tile.frame)")
        }
    }

    // MARK: For maple: what a long memory does to the grid

    /// One, two and many lines of memory under three photos of one row, one
    /// screenshot after each; then the long one while it is being edited.
    func test215d_MemoryLengthsToday() throws {
        try memoryLengths(prefix: "215-4", extra: [])
    }

    /// The same with a mock-up that keeps every memory to two lines, room
    /// for two lines under every photo, and "…" at the end. Mock-up only.
    func test215e_MemoryLengthsTwoLineMockup() throws {
        try memoryLengths(prefix: "215-5", extra: ["-MomentsMockTwoLineMemories"])
    }

    /// Mock-up: a row is only as tall as its longest memory, at most two
    /// lines with "…", and the field floats over the photos while typing.
    func test215f_MemoryLengthsRowUpToTwoMockup() throws {
        try memoryLengths(prefix: "215-6", extra: ["-MomentsMemoryMock", "rowUpToTwo"])
    }

    /// Mock-up: one line with "…" under every photo, the field floats while typing.
    func test215g_MemoryLengthsOneLineMockup() throws {
        try memoryLengths(prefix: "215-7", extra: ["-MomentsMemoryMock", "oneLine"])
    }

    private func memoryLengths(prefix: String, extra: [String]) throws {
        let app = launch(store: nil, extra: ["-MomentsUITestStressLibrary", "3000"] + extra)
        let fields = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@) AND NOT (identifier BEGINSWITH %@)",
            "library.memory.", "library.memory.other.", "library.memory.history"))
        XCTAssertTrue(fields.firstMatch.waitForExistence(timeout: 60))
        // The stress library is still being added at first; wait until the
        // count holds still so the grid stops moving.
        var last = -2
        var steady = 0
        let deadline = Date().addingTimeInterval(240)
        while steady < 3, Date() < deadline {
            let count = photoCount(in: app)
            steady = count == last && count > 0 ? steady + 1 : 0
            last = count
            Thread.sleep(forTimeInterval: 2)
        }
        Thread.sleep(forTimeInterval: 3)
        // One snapshot of the window: the memory fields on screen, top row
        // first, left to right.
        let windowElement = app.windows.firstMatch
        let snapshot = try windowElement.snapshot()
        let window = snapshot.frame
        var found: [(id: String, frame: CGRect)] = []
        func walk(_ node: XCUIElementSnapshot) {
            let identifier = node.identifier
            if identifier.hasPrefix("library.memory."),
               !identifier.hasPrefix("library.memory.other."),
               !identifier.hasPrefix("library.memory.history") {
                found.append((String(identifier.dropFirst("library.memory.".count)), node.frame))
            }
            node.children.forEach(walk)
        }
        walk(snapshot)
        var seen = Set<String>()
        let ids = found
            .filter { $0.frame.minY > window.minY + 60 && $0.frame.maxY < window.maxY - 10 && $0.frame.width > 20 }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
            .compactMap { seen.insert($0.id).inserted ? $0.id : nil }
            .prefix(8)
            .map { $0 }
        print("CHECKLIST \(prefix) library holds \(last) photos; memory fields in snapshot \(found.count), on screen \(ids.count)")
        XCTAssertGreaterThanOrEqual(ids.count, 3)
        func tops() -> String {
            ids.map { id in
                let photo = self.element(in: app, identifier: "library.photo.\(id)")
                return photo.exists ? "\(Int(photo.frame.minY))" : "-"
            }.joined(separator: " ")
        }
        print("CHECKLIST \(prefix) photo tops before: \(tops())")
        capture(app, named: "\(prefix)a-no-memories-evidence")
        let texts = [
            ("b-one-line", "Rain all day"),
            ("c-two-lines", "Lunch by the harbour, then rain"),
            ("d-many-lines", "Lunch by the harbour, then rain all afternoon, so we stayed in the café and played cards until the last ferry home"),
        ]
        for (index, (name, text)) in texts.enumerated() {
            let field = element(in: app, identifier: "library.memory.\(ids[index])")
            XCTAssertTrue(field.waitForExistence(timeout: timeout))
            field.click()
            field.typeText(text)
            if index == 2 {
                Thread.sleep(forTimeInterval: 1.5)
                print("CHECKLIST \(prefix) while typing \(name): photo tops \(tops())")
                capture(app, named: "\(prefix)d0-typing-the-long-one-evidence")
            }
            field.typeKey(.return, modifierFlags: [])
            Thread.sleep(forTimeInterval: 3)
            print("CHECKLIST \(prefix) after \(name): photo tops \(tops()); field height \(Int(field.frame.height))")
            capture(app, named: "\(prefix)\(name)-evidence")
        }
        let long = element(in: app, identifier: "library.memory.\(ids[2])")
        long.click()
        Thread.sleep(forTimeInterval: 2)
        print("CHECKLIST \(prefix) while editing the long one: photo tops \(tops()); field height \(Int(long.frame.height))")
        capture(app, named: "\(prefix)e-editing-the-long-one-evidence")
        app.typeKey(.escape, modifierFlags: [])
        app.terminate()
    }

    // MARK: For maple: Photos on a disk image that was ejected

    /// The image is mounted and Moments is open; the workflow ejects it the
    /// way Finder does while the test watches, a photo is opened, and then
    /// the workflow attaches the image again while the photo is open.
    func test210g3_EjectWhileMomentsIsOpen() throws {
        func volumes() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []).filter { $0.hasPrefix("Trip Photos") } }
        let started = Date()
        let app = launch(store: try keptStore("image"), extra: [])
        XCTAssertGreaterThanOrEqual(photoCount(in: app), 3)
        Thread.sleep(forTimeInterval: 3)
        let note = element(in: app, identifier: "import.missingFolder")
        print("CHECKLIST 217 open: volumes \(volumes()); note \(note.exists ? describe(note) : "none")")
        captureScreen(named: "217-1-open-with-the-disk-evidence")
        var gone: TimeInterval?
        while gone == nil, Date().timeIntervalSince(started) < 150 {
            if volumes().isEmpty { gone = Date().timeIntervalSince(started) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("CHECKLIST 217 ejected after \(gone.map { String(format: "%.1f s", $0) } ?? "never")")
        Thread.sleep(forTimeInterval: 4)
        print("CHECKLIST 217 4 s after eject: volumes \(volumes()); note \(note.exists ? describe(note) : "none")")
        capture(app, named: "217-2-just-after-eject-evidence")
        let viewerNote = element(in: app, identifier: "viewer.diskNotConnected")
        openFirstPhoto(in: app)
        Thread.sleep(forTimeInterval: 5)
        print("CHECKLIST 217 viewer after eject: volumes \(volumes()); viewer note \(viewerNote.exists ? describe(viewerNote) : "none")")
        capture(app, named: "217-3-viewer-after-eject-evidence")
        var back: TimeInterval?
        let opened = Date()
        while back == nil, Date().timeIntervalSince(opened) < 90 {
            if !volumes().isEmpty { back = Date().timeIntervalSince(opened) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("CHECKLIST 217 image attached again by the workflow: \(back.map { String(format: "%.1f s after opening the photo", $0) } ?? "no")")
        Thread.sleep(forTimeInterval: 4)
        print("CHECKLIST 217 viewer after the disk is back: viewer note \(viewerNote.exists ? describe(viewerNote) : "none")")
        capture(app, named: "217-4-viewer-after-the-disk-is-back-evidence")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 2)
        print("CHECKLIST 217 library after the disk is back: note \(note.exists ? describe(note) : "none")")
        capture(app, named: "217-5-library-after-the-disk-is-back-evidence")
        app.terminate()
    }

    /// Imports a folder from a disk image (the workflow attaches it).
    func test210g1_ImportFromADiskImage() throws {
        let volume = URL(fileURLWithPath: "/Volumes/Trip Photos")
        XCTAssertTrue(FileManager.default.fileExists(atPath: volume.path), "The disk image is not mounted")
        let app = launch(store: try keptStore("image"), extra: [])
        try importFolder(volume.appendingPathComponent("Synthetic Trip A"), in: app)
        XCTAssertEqual(photoCount(in: app), 3)
        capture(app, named: "216-1-imported-from-a-disk-image-evidence")
        app.terminate()
    }

    /// The workflow ejected the image and left its file where it was, as
    /// someone who ejects a disk image does. Moments opens again.
    func test210g2_ReopenAfterEjectingTheImage() throws {
        func volumes() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [] }
        print("CHECKLIST 216 before launch: volumes \(volumes())")
        let started = Date()
        let app = launch(store: try keptStore("image"), extra: [])
        var back: TimeInterval?
        let note = element(in: app, identifier: "import.missingFolder")
        while Date().timeIntervalSince(started) < 20 {
            if back == nil, volumes().contains(where: { $0.hasPrefix("Trip Photos") }) { back = Date().timeIntervalSince(started) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("CHECKLIST 216 after launch: volumes \(volumes()); image back after \(back.map { String(format: "%.1f s", $0) } ?? "never"); missing-folder note: \(note.exists ? describe(note) : "none")")
        capture(app, named: "216-2-moments-after-relaunch-evidence")
        captureScreen(named: "216-3-whole-screen-after-relaunch-evidence")
        let viewerNote = element(in: app, identifier: "viewer.diskNotConnected")
        openFirstPhoto(in: app)
        Thread.sleep(forTimeInterval: 5)
        print("CHECKLIST 216 after opening a photo: volumes \(volumes()); viewer note \(viewerNote.exists ? describe(viewerNote) : "none")")
        capture(app, named: "216-4-viewer-after-relaunch-evidence")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertNil(back, "Moments attached the ejected disk image again")
        XCTAssertTrue(note.exists && describe(note).contains("isn't connected"), "no disk-not-connected note")
        app.terminate()
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        finder.typeKey("c", modifierFlags: [.command, .shift])
        Thread.sleep(forTimeInterval: 2)
        captureScreen(named: "216-5-finder-computer-evidence")
    }

    // MARK: #209 Apple Photos (needs Photos access on the runner)

    /// #209, first launch: import the synthetic album from Apple Photos.
    func test209p1_ImportTheSyntheticAlbum() throws {
        let app = launchUserStore(extra: [])
        let start = photoCount(in: app)
        app.typeKey("p", modifierFlags: [.command, .shift])
        let albums = app.radioButtons["Albums"]
        XCTAssertTrue(albums.waitForExistence(timeout: timeout), "The Apple Photos sheet did not open")
        Thread.sleep(forTimeInterval: 2)
        albums.click()
        let album = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@", "Synthetic Checklist Album", "Synthetic Checklist Album")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: timeout), "The synthetic album is not listed: \(app.sheets.firstMatch.debugDescription.prefix(4000))")
        album.click()
        app.buttons["Count selection"].click()
        let importButton = app.sheets.firstMatch.buttons["Import"]
        XCTAssertTrue(importButton.waitForExistence(timeout: timeout))
        capture(app, named: "209-0a-photos-sheet-album-evidence")
        importButton.click()
        waitUntil(timeout: 120) { self.photoCount(in: app) >= start + 3 }
        app.sheets.firstMatch.buttons["Close"].click()
        XCTAssertEqual(photoCount(in: app), start + 3)
        capture(app, named: "209-0b-album-imported-evidence")
        print("CHECKLIST 209 user-store photos after the album import: \(photoCount(in: app))")
        app.terminate()
    }

    /// #209 item 1: two photos added to the album and one elsewhere while
    /// Moments was closed; only the two are offered and imported.
    func test209p2_NewPhotosAddedWhileClosed() throws {
        let app = launchUserStore(extra: [])
        let start = photoCount(in: app)
        let row = element(in: app, identifier: "photosImport.newPhotos")
        XCTAssertTrue(row.waitForExistence(timeout: 60), "No new-photos row at launch")
        print("CHECKLIST 209-1 row: \(describe(row))")
        capture(app, named: "209-1a-new-photos-row-evidence")
        XCTAssertTrue(describe(row).contains("2 new photo"), "Expected 2 new photos: \(describe(row))")
        element(in: app, identifier: "photosImport.importNew").click()
        waitUntil(timeout: 60) { self.photoCount(in: app) >= start + 2 }
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(photoCount(in: app), start + 2, "Import new photos did not add exactly two")
        capture(app, named: "209-1b-imported-the-two-evidence")
        app.terminate()
    }

    /// #209 items 2 and 5: a photo deleted in Photos and one more added, at
    /// 900×600; the deleted-photo note closes and stays closed.
    func test209p3_DeletedPhotoNoteAtTheSmallWindow() throws {
        var app = launchUserStore(extra: ["-MomentsUITestSmallWindow"])
        let start = photoCount(in: app)
        let missing = element(in: app, identifier: "photosImport.missing")
        XCTAssertTrue(missing.waitForExistence(timeout: 60), "No note for the photo deleted in Photos")
        print("CHECKLIST 209-2 row: \(describe(missing))")
        Thread.sleep(forTimeInterval: 2)
        capture(app, named: "209-5-small-window-photos-notes-evidence")
        XCTAssertEqual(photoCount(in: app), start, "The deleted photo left Moments")
        element(in: app, identifier: "photosImport.missing.close").click()
        app.terminate()
        app = launchUserStore(extra: [])
        _ = photoCount(in: app)
        XCTAssertFalse(missing.waitForExistence(timeout: 10), "The closed note came back")
        capture(app, named: "209-2-note-stays-closed-evidence")
    }

    /// #209 item 4, as far as one Mac can show it: the workflow rewrites the
    /// store's Photos identifiers as another Mac would have them, keeping the
    /// cloud identifiers. Moments finds the photos again, and importing all
    /// photos adds only the two it never had.
    func test209p4_ALibraryFromAnotherMacIsRelinked() throws {
        let app = launchUserStore(extra: [])
        let start = photoCount(in: app)
        let row = element(in: app, identifier: "photosImport.relinked")
        let found = row.waitForExistence(timeout: 90)
        if !found {
            capture(app, named: "209-4x-no-found-again-row-evidence")
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "photosImport.")).allElementsBoundByIndex
            print("CHECKLIST 209-4 rows instead: \(rows.map { self.describe($0) })")
        }
        XCTAssertTrue(found, "No found-again row")
        print("CHECKLIST 209-4 row: \(describe(row))")
        capture(app, named: "209-4a-found-again-evidence")
        app.typeKey("p", modifierFlags: [.command, .shift])
        let count = app.buttons["Count selection"]
        XCTAssertTrue(count.waitForExistence(timeout: timeout), "The Apple Photos sheet did not open")
        app.radioButtons["All photos"].click()
        count.click()
        let importButton = app.sheets.firstMatch.buttons["Import"]
        XCTAssertTrue(importButton.waitForExistence(timeout: timeout))
        importButton.click()
        waitUntil(timeout: 90) { self.photoCount(in: app) >= start + 2 }
        Thread.sleep(forTimeInterval: 5)
        app.sheets.firstMatch.buttons["Close"].click()
        let end = photoCount(in: app)
        print("CHECKLIST 209-4 photos before \(start), after importing all \(end)")
        capture(app, named: "209-4b-import-all-no-duplicates-evidence")
        XCTAssertEqual(end, start + 2, "Import all photos should add only the two photos Moments never had")
    }

    // MARK: Helpers

    private func launch(store: URL?, extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en", "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        if let store {
            arguments += ["-MomentsUITestStoreDirectory", store.path]
        } else {
            arguments += ["-MomentsUITesting"]
        }
        app.launchArguments = arguments + extra
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: timeout), "Moments is not the frontmost app")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: timeout), "Moments opened no window")
        return app
    }

    /// The runner's own library, as a user would open Moments: no test
    /// store, so the launch check of Apple Photos runs. Hosted Mac only.
    private func launchUserStore(extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en", "-ApplePersistenceIgnoreState", "YES"] + extra
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: timeout))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: timeout))
        return app
    }

    private func element(in app: XCUIApplication, identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func describe(_ element: XCUIElement) -> String {
        guard element.exists else { return "(gone)" }
        let texts = element.staticTexts.allElementsBoundByIndex.map { ($0.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? $0.label }
        return ([element.label] + texts).filter { !$0.isEmpty }.joined(separator: " | ")
    }

    private func photoCount(in app: XCUIApplication) -> Int {
        let count = element(in: app, identifier: "library.photoCount")
        guard count.waitForExistence(timeout: 10) else {
            return element(in: app, identifier: "library.firstLaunch").exists ? 0 : -1
        }
        let raw = (count.value as? String) ?? count.label
        return Int(raw.filter(\.isNumber)) ?? -1
    }

    private func finishedImports(in app: XCUIApplication) -> String {
        let probe = element(in: app, identifier: "import.finished")
        XCTAssertTrue(probe.waitForExistence(timeout: timeout), "The app does not say when an import ends")
        return probe.label
    }

    private func waitForImport(in app: XCUIApplication, after label: String, timeout: TimeInterval = 120) {
        let probe = element(in: app, identifier: "import.finished")
        let finished = NSPredicate(format: "label != %@", label)
        let result = XCTWaiter.wait(for: [expectation(for: finished, evaluatedWith: probe)], timeout: timeout)
        XCTAssertEqual(result, .completed, "The import did not finish (\(probe.label))")
        Thread.sleep(forTimeInterval: 1)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
    }

    private func importFolder(_ folder: URL, in app: XCUIApplication) throws {
        let before = finishedImports(in: app)
        guard openImportPanel(folder, in: app) else { return XCTFail("The folder import panel could not be opened") }
        waitForImport(in: app, after: before)
    }

    private func openImportPanel(_ folder: URL, in app: XCUIApplication) -> Bool {
        app.typeKey("i", modifierFlags: [.command, .shift])
        return (try? choose(folder, inPanelOf: app, button: "Import Folder…")) != nil
    }

    /// Picks a folder in an open panel by typing its path.
    private func choose(_ folder: URL, inPanelOf app: XCUIApplication, button: String) throws {
        let panel = app.dialogs.firstMatch
        guard panel.waitForExistence(timeout: timeout) else { throw ChecklistError.noPanel }
        app.typeKey("g", modifierFlags: [.command, .shift])
        let pathField = app.sheets.firstMatch.textFields.firstMatch
        guard pathField.waitForExistence(timeout: timeout) else { throw ChecklistError.noPanel }
        pathField.click()
        pathField.typeKey("a", modifierFlags: .command)
        pathField.typeText(folder.path)
        pathField.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        let chooseButton = panel.buttons[button]
        if chooseButton.waitForExistence(timeout: 5) {
            chooseButton.click()
        } else {
            print("CHECKLIST panel buttons: \(panel.buttons.allElementsBoundByIndex.map(\.title))")
            app.typeKey(.return, modifierFlags: [])
        }
    }

    private func openAbout(in app: XCUIApplication) -> XCUIElement {
        app.typeKey(",", modifierFlags: .command)
        let page = element(in: app, identifier: "settings.page")
        XCTAssertTrue(page.waitForExistence(timeout: timeout), "Settings did not open")
        let version = element(in: app, identifier: "settings.about-version")
        for _ in 0..<10 where !(version.exists && version.isHittable) {
            page.scroll(byDeltaX: 0, deltaY: -400)
        }
        XCTAssertTrue(version.waitForExistence(timeout: timeout), "Settings has no About section")
        return version
    }

    /// Opens the photo of the first grid cell and zooms it to twice its
    /// size: the stripes and fine print are sharp only from the original.
    private func openFirstPhoto(in app: XCUIApplication) {
        app.activate()
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo.")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: timeout))
        photo.doubleClick()
        XCTAssertTrue(element(in: app, identifier: "viewer").waitForExistence(timeout: timeout), "The viewer did not open")
    }

    private func openFirstPhotoZoomed(in app: XCUIApplication, named name: String) {
        app.activate()
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo.")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: timeout))
        photo.doubleClick()
        let image = element(in: app, identifier: "viewer.image")
        XCTAssertTrue(image.waitForExistence(timeout: timeout), "The viewer did not open")
        Thread.sleep(forTimeInterval: 3)
        image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        Thread.sleep(forTimeInterval: 1.5)
        let attachment = XCTAttachment(screenshot: image.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
    }

    private func sampleDataStrings() throws -> [String] {
        guard let repo = environment["MOMENTS_CHECKLIST_REPO"] else { return [] }
        let data = try Data(contentsOf: URL(fileURLWithPath: repo).appendingPathComponent("demo/sample-data.json"))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        var strings = Set<String>()
        for asset in json?["assets"] as? [[String: Any]] ?? [] {
            for key in ["place", "scene"] { if let s = asset[key] as? String, s.count > 3 { strings.insert(s) } }
            for (_, s) in asset["titleLabels"] as? [String: String] ?? [:] where s.count > 3 { strings.insert(s) }
        }
        return Array(strings)
    }

    // MARK: Finder

    private func openInFinder(_ folder: URL) throws -> XCUIElement {
        NSWorkspace.shared.open(folder)
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        let window = finder.windows[folder.lastPathComponent]
        guard window.waitForExistence(timeout: timeout) else {
            print("CHECKLIST Finder windows: \(finder.windows.allElementsBoundByIndex.map(\.title))")
            throw ChecklistError.noFinderWindow(folder.lastPathComponent)
        }
        return window
    }

    private func finderItem(named name: String, in window: XCUIElement) throws -> XCUIElement {
        let matches = window.descendants(matching: .any)
            .matching(NSPredicate(format: "value == %@ OR label == %@ OR title == %@", name, name, name))
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let hit = matches.allElementsBoundByIndex.first(where: { $0.isHittable }) { return hit }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let tree = String(window.debugDescription.prefix(6000))
        print("CHECKLIST Finder tree:\n\(tree)")
        throw ChecklistError.noFinderItem(name)
    }

    private func closeFinderWindows() {
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        guard finder.state == .runningForeground else { return }
        finder.typeKey("w", modifierFlags: [.command, .option])
    }

    /// A point in Moments' window that the Finder window does not cover.
    private func dropPoint(in app: XCUIApplication, avoiding other: XCUIElement) -> XCUICoordinate {
        let window = app.windows.firstMatch
        let frame = window.frame
        let covered = other.frame
        for (dx, dy) in [(0.85, 0.3), (0.85, 0.7), (0.5, 0.3), (0.15, 0.3), (0.5, 0.8), (0.15, 0.8)] {
            let point = CGPoint(x: frame.minX + frame.width * dx, y: frame.minY + frame.height * dy)
            if !covered.contains(point) {
                print("CHECKLIST drop at \(point) in window \(frame), Finder at \(covered)")
                return window.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy))
            }
        }
        print("CHECKLIST Finder covers Moments: window \(frame), Finder \(covered)")
        return window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
    }

    // MARK: Evidence

    private func capture(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func captureWindow(containing identifier: String, in app: XCUIApplication, named name: String) {
        let window = app.windows.containing(.any, identifier: identifier).firstMatch
        let attachment = XCTAttachment(screenshot: window.exists ? window.screenshot() : XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func captureScreen(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The dashed drop frame shows only while a drag is held, when this test
    /// cannot take a screenshot itself; screencapture takes one after a delay.
    private func startScreenRecording(name: String, delay: TimeInterval) {
        guard let out = try? work().appendingPathComponent("\(name)-evidence.png") else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep \(delay); /usr/sbin/screencapture -x '\(out.path)'"]
        do { try process.run() } catch { print("CHECKLIST screencapture could not start: \(error)") }
    }

    /// Settings is taller than the runner's screen: scroll until the button
    /// can be clicked.
    private func bringIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout))
        let scroll = app.windows.containing(.any, identifier: "settings.page").firstMatch.scrollViews.firstMatch
        for delta in [-400.0, -400, -400, -400, 400, 400, 400, 400, 400, 400] where !element.isHittable {
            if scroll.exists { scroll.scroll(byDeltaX: 0, deltaY: delta) } else { element.scroll(byDeltaX: 0, deltaY: delta) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("CHECKLIST \(element.identifier) hittable: \(element.isHittable) at \(element.frame)")
    }

    private func attachRecording(named name: String) {
        guard let file = try? work().appendingPathComponent("\(name)-evidence.png") else { return }
        waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: file.path) }
        guard FileManager.default.fileExists(atPath: file.path) else {
            print("CHECKLIST \(name): screencapture wrote nothing")
            return
        }
        let attachment = XCTAttachment(contentsOfFile: file)
        attachment.name = "\(name)-evidence"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum ChecklistError: Error {
        case noPanel
        case noFinderWindow(String)
        case noFinderItem(String)
    }
}
