import AppKit
import XCTest

/// Review run only, never for main: the states a whole-app review needs as
/// screenshots. A first import of a big folder, a second folder picked while
/// one is importing, folders that can't be imported, and a custom AI model
/// that answers with each kind of failure (a fake service on this Mac).
///
/// Skipped unless the workflow sets MOMENTS_REVIEW. Synthetic photos only,
/// made by scripts/make_synthetic_photo_folder.swift; nothing real is read
/// or sent anywhere. Shots are named like the release tour's, so
/// scripts/contact_sheet.py lays them out and prints them in the job log.
final class MomentsReviewUITests: XCTestCase {
    private let timeout: TimeInterval = 15
    private var app = XCUIApplication()
    private var group = ""
    private var groupTitle = ""
    private var shots: [[String: String]] = []
    private var store: URL?
    private let language = "zh-Hans"

    private var folders: URL {
        let path: String = ProcessInfo.processInfo.environment["MOMENTS_REVIEW_FOLDERS"] ?? "/tmp/review"
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let asked: String = ProcessInfo.processInfo.environment["MOMENTS_REVIEW"] ?? ""
        try XCTSkipIf(asked.isEmpty, "Review run only")
        continueAfterFailure = false
        shots = []
        group = ""
    }

    override func tearDown() {
        if !group.isEmpty {
            let manifest: [String: Any] = ["language": language, "group": group, "groupTitle": groupTitle, "shots": shots]
            if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                attachment.name = "tour.\(language).manifest.\(group)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            app.terminate()
        }
        if let store { try? FileManager.default.removeItem(at: store) }
        super.tearDown()
    }

    // MARK: Imports

    /// The first import, from the first-launch page: what the page shows
    /// while 2,500 photos come in, and what happens when the person picks a
    /// second folder because nothing seemed to happen.
    func test20FirstImport() {
        begin("20", "第一次导入（空图库）", extra: ["-moments.library.firstLaunchCompleted", "NO"])
        guard find("library.firstLaunch", timeout: 30) != nil else {
            note("no first-launch page")
            return
        }
        settle(1.0)
        shot("01", "第一次打开：还没有照片")
        let start: String = finishedLabel()
        guard choose(folders.appendingPathComponent("big1")) else { return }
        settle(1.5)
        note("t+1.5s progress=\(exists("import.progress.indicator")) firstLaunch=\(exists("library.firstLaunch")) finished=\(finishedLabel())")
        shot("02", "正在导入 2500 张（选完 1.5 秒）")
        settle(3.0)
        note("t+4.5s progress=\(exists("import.progress.indicator")) firstLaunch=\(exists("library.firstLaunch")) finished=\(finishedLabel())")
        shot("03", "正在导入 2500 张（选完 4.5 秒）")
        let before: String = finishedLabel()
        note("before second pick: finished=\(before) (at start \(start))")
        // Nothing seemed to happen, so the person picks a folder again.
        guard choose(folders.appendingPathComponent("small")) else { return }
        settle(1.0)
        shot("04", "又选了一个 40 张的文件夹")
        waitForFinish(after: before, seconds: 240)
        settle(3.0)
        note("photo count after both: \(photoCount()) (picked 2500 + 40)")
        shot("05", "两次都结束后的图库")
    }

    /// A second folder picked while a big one is importing. The big one is
    /// 6,000 photos, so it is still reading when the second pick lands.
    func test21SecondImport() {
        begin("21", "导入中又选了一个文件夹")
        guard importAndWait(folders.appendingPathComponent("small")) else { return }
        settle(1.0)
        let before: String = finishedLabel()
        guard choose(folders.appendingPathComponent("big3")) else { return }
        settle(2.0)
        noteStatus("big3 running")
        shot("01", "正在导入 6000 张：状态行")
        guard choose(folders.appendingPathComponent("mid")) else { return }
        settle(0.8)
        noteStatus("just after picking mid")
        shot("02", "刚又选了一个 500 张的文件夹")
        if let resume = find("import.resume", timeout: 1) {
            resume.click()
            settle(0.8)
            noteStatus("after clicking Resume")
            shot("03", "点了「继续」")
        } else {
            note("no Resume button")
        }
        settle(2.5)
        noteStatus("2.5 s later")
        shot("04", "又过了 2.5 秒")
        waitForFinish(after: before, seconds: 240)
        settle(4.0)
        noteStatus("at the end")
        note("photo count after all: \(photoCount()) (picked 40 + 6000 + 500)")
        shot("05", "都结束后的图库")
    }

    /// The import row's buttons and words, for the notes.
    private func noteStatus(_ when: String) {
        let row = app.descendants(matching: .any).matching(identifier: "import.progress").firstMatch
        let texts: [String] = row.exists ? row.staticTexts.allElementsBoundByIndex.map { (text: XCUIElement) -> String in text.label } : []
        note("\(when): cancel=\(exists("import.cancel")) resume=\(exists("import.resume")) row=\(texts) count=\(photoCount()) \(finishedLabel())")
    }

    /// Folders that can't be imported, and one where some files can't be read.
    func test22FailedImports() {
        begin("22", "导入不成功的几种情况")
        guard importAndWait(folders.appendingPathComponent("small")) else { return }
        let start: Int = photoCount()
        guard choose(folders.appendingPathComponent("shots")) else { return }
        settle(4.0)
        shot("01", "只有截屏的文件夹")
        guard choose(folders.appendingPathComponent("junk")) else { return }
        settle(4.0)
        shot("02", "照片全都读不了的文件夹")
        let before: String = finishedLabel()
        guard choose(folders.appendingPathComponent("mixed")) else { return }
        settle(1.0)
        shot("03", "30 张能读、10 张读不了：导入中")
        waitForFinish(after: before, seconds: 120)
        settle(2.0)
        note("photo count: \(start) -> \(photoCount()) (the folder holds 30 good and 10 unreadable files)")
        shot("04", "导入结束后")
        noteSections("after mixed")
        let window: XCUIElement = app.windows.firstMatch
        for _ in 0..<10 {
            window.scroll(byDeltaX: 0, deltaY: -1500)
            settle(0.2)
        }
        settle(1.5)
        noteSections("scrolled down")
        shot("05", "滚到最下面：读不了的文件在哪")
        if let cell = lastPhotoCell() {
            cell.click()
            settle(0.5)
            app.typeKey(.space, modifierFlags: [])
            settle(2.0)
            shot("06", "打开最后一张")
            app.typeKey(.escape, modifierFlags: [])
            settle(1.0)
        }
    }

    /// Every library section's label, for the notes.
    private func noteSections(_ when: String) {
        let sections = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.section."))
        let labels: [String] = sections.allElementsBoundByIndex.map { (section: XCUIElement) -> String in "\(section.identifier)=\(section.label)" }
        note("\(when): sections \(labels)")
    }

    /// The last photo cell the library shows, if any.
    private func lastPhotoCell() -> XCUIElement? {
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo."))
        let all: [XCUIElement] = cells.allElementsBoundByIndex
        note("photo cells on screen: \(all.count)")
        return all.last { (cell: XCUIElement) -> Bool in cell.isHittable }
    }

    /// The chapter date editor on an imported chapter: what it opens with,
    /// and what Apply does when nothing was changed.
    func test25ChapterDates() {
        begin("25", "篇章日期")
        guard importAndWait(folders.appendingPathComponent("small")) else { return }
        guard let trips = find("sidebar.trips") else { return }
        trips.click()
        settle(2.0)
        shot("01", "篇章页")
        guard let dates = findPrefix("trips.card.dates.", timeout: 10) else {
            note("no chapter date button")
            return
        }
        note("card date line: \(dates.label)")
        dates.click()
        settle(1.0)
        let start = find("trips.dates.start", timeout: 5)
        let end = find("trips.dates.end", timeout: 5)
        note("editor opens with start=\(String(describing: start?.value)) end=\(String(describing: end?.value)) preview=\(find("trips.dates.preview", timeout: 2)?.label ?? "")")
        note("apply enabled=\(find("trips.dates.apply", timeout: 2)?.isEnabled ?? false)")
        shot("02", "打开篇章日期")
        if let apply = find("trips.dates.apply", timeout: 2), apply.isEnabled {
            apply.click()
            settle(2.5)
            if let after = findPrefix("trips.card.dates.", timeout: 5) { note("card date line after Apply: \(after.label)") }
            shot("03", "什么都没改，直接点「应用」之后")
        }
    }

    /// A first import of a folder where no file can be read: what the
    /// library shows for them.
    func test26UnreadableOnly() {
        begin("26", "只有读不了的文件")
        guard importAndWait(folders.appendingPathComponent("junk")) else { return }
        settle(2.0)
        note("photo count: \(photoCount()) (the folder holds 5 unreadable files)")
        noteSections("junk only")
        shot("01", "时刻页")
        if let cell = lastPhotoCell() {
            cell.click()
            settle(0.5)
            app.typeKey(.space, modifierFlags: [])
            settle(2.0)
            shot("02", "打开其中一张")
            app.typeKey(.escape, modifierFlags: [])
            settle(1.0)
        }
    }

    /// The date editor on a chapter when later, everyday photos exist:
    /// what the preview says, and what Return does.
    func test27DatesThenReturn() {
        begin("27", "篇章日期：直接回车")
        guard importAndWait(folders.appendingPathComponent("small")) else { return }
        guard importAndWait(folders.appendingPathComponent("later")) else { return }
        settle(3.0)
        note("photo count: \(photoCount())")
        guard let trips = find("sidebar.trips") else { return }
        trips.click()
        settle(2.5)
        // The usual-places question comes up after the second folder.
        let later: XCUIElement = app.buttons[localized("Later")]
        if later.waitForExistence(timeout: 5) {
            later.click()
            settle(1.5)
            note("answered the usual-places question with Later")
        }
        let buttons = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "trips.card.dates."))
        let all: [XCUIElement] = buttons.allElementsBoundByIndex
        let labels: [String] = all.map { (button: XCUIElement) -> String in button.label }
        note("chapter date lines: \(labels)")
        shot("01", "篇章页")
        guard let january = all.first(where: { (button: XCUIElement) -> Bool in button.label.contains("2024/1/1") }) ?? all.last else {
            note("no chapter date button")
            return
        }
        january.click()
        settle(1.0)
        let start = find("trips.dates.start", timeout: 5)
        let end = find("trips.dates.end", timeout: 5)
        note("editor opens with start=\(String(describing: start?.value)) end=\(String(describing: end?.value)) preview=\(find("trips.dates.preview", timeout: 2)?.label ?? "")")
        shot("02", "打开 1 月那个篇章的日期")
        app.typeKey(.return, modifierFlags: [])
        settle(3.0)
        let after: [String] = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "trips.card.dates.")).allElementsBoundByIndex.map { (button: XCUIElement) -> String in button.label }
        note("chapter date lines after Return: \(after)")
        note("photo count: \(photoCount())")
        shot("03", "什么都没改，直接按回车之后")
    }

    // MARK: A custom AI model that fails

    /// Settings → AI with a fake OpenAI-compatible service on this Mac
    /// (started by the workflow): each model name makes it answer with one
    /// kind of failure. Then a memory and the Chapters page with the model
    /// refusing the key, and Settings again after a relaunch.
    func test23CustomModelFailures() {
        begin("23", "自定义 AI 模型出错时")
        guard importAndWait(folders.appendingPathComponent("small")) else { return }
        guard let settings = openSettings() else { return }
        guard let address = scrollTo("settings.ai-address") else {
            note("no AI address field")
            return
        }
        settle(0.8)
        shot("01", "AI 设置：刚打开", base: settings)
        replace(address, with: "http://127.0.0.1:8765/v1")
        guard let model = find("settings.ai-model"), let key = find("settings.ai-key") else {
            note("no model or key field")
            return
        }
        replace(model, with: "ok")
        key.click()
        key.typeText("sk-review-fake-0000")
        settle(5.0)
        shot("02", "假服务正常回答", base: settings)
        let cases: [(String, String)] = [
            ("e401", "密钥不对（401）"),
            ("e402", "余额用完（402，DeepSeek 的写法）"),
            ("e429q", "额度用完（429 insufficient_quota，OpenAI 的写法）"),
            ("e429r", "请求太快被限流（429）"),
            ("e403", "所在地区不支持（403）"),
            ("e404", "模型名不对（404）"),
            ("e500", "服务商出错（500）"),
            ("e502html", "网关出错（502，返回网页）"),
            ("e503", "服务商过载（503）"),
            ("badjson", "回答不是要的格式（200）")
        ]
        var index = 3
        for (name, title) in cases {
            replace(model, with: name)
            settle(5.0)
            shot(String(format: "%02d", index), title, base: settings)
            index += 1
        }
        replace(model, with: "ok")
        replace(address, with: "http://127.0.0.1:1/v1")
        settle(5.0)
        shot(String(format: "%02d", index), "地址上没有服务（连不上）", base: settings)
        index += 1
        replace(address, with: "http://fake-ai.example:8765/v1")
        settle(5.0)
        shot(String(format: "%02d", index), "http:// 加域名（服务其实开着）", base: settings)
        index += 1
        replace(address, with: "http://localhost:8765/v1")
        settle(5.0)
        shot(String(format: "%02d", index), "http://localhost", base: settings)
        index += 1
        // The key went bad: every call from now on is refused.
        replace(address, with: "http://127.0.0.1:8765/v1")
        replace(model, with: "e401")
        settle(5.0)
        shot(String(format: "%02d", index), "最后留在：密钥不对", base: settings)
        index += 1
        app.typeKey("w", modifierFlags: .command)
        settle(1.0)

        if let photo = findPrefix("library.photo.", timeout: 20) {
            let photoID = String(photo.identifier.dropFirst("library.photo.".count))
            if let memory = find("library.memory.\(photoID)") {
                memory.click()
                memory.typeText("Synthetic memory: the cafe by the river was quiet in the afternoon.")
                memory.typeText("\r")
                settle(0.3)
                note("after writing: organizing mark=\(app.staticTexts[localized("AI is organizing…")].exists)")
                shot(String(format: "%02d", index), "写完一句回忆（0.3 秒）")
                index += 1
                settle(1.5)
                shot(String(format: "%02d", index), "写完一句回忆（1.8 秒）")
                index += 1
                settle(5.0)
                note("6.8 s after writing: organizing mark=\(app.staticTexts[localized("AI is organizing…")].exists)")
                shot(String(format: "%02d", index), "写完一句回忆（6.8 秒）")
                index += 1
            } else {
                note("no memory field")
            }
        } else {
            note("no photo")
        }

        if let trips = find("sidebar.trips") {
            trips.click()
            settle(10.0)
            shot(String(format: "%02d", index), "篇章页（判断篇章类型时也问这个模型）")
            index += 1
            if let library = find("sidebar.library") { library.click() }
            settle(1.0)
        }

        app.terminate()
        launchApp(extra: [])
        guard let again = openSettings() else { return }
        _ = scrollTo("settings.ai-address")
        settle(3.0)
        shot(String(format: "%02d", index), "重新打开 App 后的 AI 设置", base: again)
        index += 1
        let page = find("settings.page", timeout: 3)
        for _ in 0..<3 { page?.scroll(byDeltaX: 0, deltaY: -300) }
        settle(1.0)
        shot(String(format: "%02d", index), "往下：篇章类型", base: again)
    }

    /// The long error texts in Settings → AI seen whole (the status row
    /// scrolled up), a service that takes the request and never answers,
    /// and one memory written while the key is refused (the fake service's
    /// log shows how many requests it makes, with a hash of the words).
    func test24AIStatusDetails() {
        begin("24", "AI 报错补拍")
        guard importAndWait(folders.appendingPathComponent("small")) else { return }
        guard let settings = openSettings() else { return }
        guard let address = scrollTo("settings.ai-address") else {
            note("no AI address field")
            return
        }
        replace(address, with: "http://127.0.0.1:8765/v1")
        guard let model = find("settings.ai-model"), let key = find("settings.ai-key") else {
            note("no model or key field")
            return
        }
        replace(model, with: "ok")
        key.click()
        key.typeText("sk-review-fake-0000")
        settle(5.0)
        let page = find("settings.page", timeout: 3)
        page?.scroll(byDeltaX: 0, deltaY: -260)
        settle(1.0)
        shot("01", "正常（往下滚一点，状态行整行可见）", base: settings)
        let cases: [(String, String)] = [
            ("e401", "密钥不对（401）整句"),
            ("e429q", "额度用完（429）整句"),
            ("e429r", "限流（429）整句")
        ]
        var index = 2
        for (name, title) in cases {
            replace(model, with: name)
            settle(5.0)
            noteSettingsTexts(name)
            shot(String(format: "%02d", index), title, base: settings)
            index += 1
        }
        replace(model, with: "slow")
        settle(5.0)
        noteSettingsTexts("slow 5 s")
        shot(String(format: "%02d", index), "服务收了请求不回答：5 秒", base: settings)
        index += 1
        settle(124.0)
        noteSettingsTexts("slow 129 s")
        shot(String(format: "%02d", index), "服务收了请求不回答：129 秒", base: settings)
        index += 1
        replace(model, with: "e401")
        settle(5.0)
        app.typeKey("w", modifierFlags: .command)
        settle(1.0)
        guard let photo = findPrefix("library.photo.", timeout: 20) else {
            note("no photo")
            return
        }
        let photoID = String(photo.identifier.dropFirst("library.photo.".count))
        guard let memory = find("library.memory.\(photoID)") else {
            note("no memory field")
            return
        }
        memory.click()
        memory.typeText("Synthetic memory: a second look at the river cafe.")
        memory.typeText("\r")
        settle(4.0)
        shot(String(format: "%02d", index), "密钥被拒时写一句回忆（4 秒）")
        index += 1
        note("memory written at \(Date())")
        if let trips = find("sidebar.trips") {
            trips.click()
            settle(6.0)
            note("chapters opened at \(Date())")
            if let library = find("sidebar.library") { library.click() }
            settle(4.0)
        }
        note("see the fake service's log for how many memory requests came")
    }

    /// Every text in the Settings window that looks like a status, for the notes.
    private func noteSettingsTexts(_ when: String) {
        let predicate = NSPredicate(format: "label MATCHES %@", "^(4|5)[0-9][0-9]:.*|.*(连不上|测试|读不懂|错误|成功|Testing).*")
        let texts: [String] = app.staticTexts.matching(predicate).allElementsBoundByIndex.map { (text: XCUIElement) -> String in text.label }
        note("\(when): \(texts)")
    }

    // MARK: Recording

    private func begin(_ group: String, _ title: String, extra: [String] = []) {
        self.group = group
        groupTitle = title
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("moments-review-\(group)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = folder
        launchApp(extra: extra)
    }

    private func launchApp(extra: [String]) {
        app = XCUIApplication()
        var arguments: [String] = [
            "-MomentsUITestStoreDirectory", store?.path ?? NSTemporaryDirectory(),
            "-ApplePersistenceIgnoreState", "YES",
            "-NSQuitAlwaysKeepsWindows", "NO",
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", "zh_CN"
        ]
        arguments += extra
        app.launchArguments = arguments
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: timeout), "Moments is not the frontmost app")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: timeout), "Moments opened no window")
        zoomWindow()
    }

    private func note(_ text: String) {
        print("REVIEW-NOTE \(group): \(text)")
    }

    private func shot(_ id: String, _ title: String, base: XCUIElement? = nil) {
        app.assertForeground()
        let name = "tour.\(language).\(group)-\(id)"
        let window: XCUIElement = base ?? app.windows.firstMatch
        var area: CGRect = window.frame
        let queries: [XCUIElementQuery] = [app.sheets, app.popovers, app.menus, app.dialogs]
        for query in queries {
            for element in query.allElementsBoundByIndex where element.exists {
                let frame: CGRect = element.frame
                if frame.width > 4 && frame.height > 4 { area = area.union(frame) }
            }
        }
        area = area.insetBy(dx: -6, dy: -6)
        if let screen = NSScreen.main {
            let visible: CGRect = screen.visibleFrame
            let top: CGRect = CGRect(x: visible.minX, y: screen.frame.maxY - visible.maxY, width: visible.width, height: visible.height)
            let inside: CGRect = area.intersection(top)
            if !inside.isNull, inside.width > 10, inside.height > 10 { area = inside }
        }
        let data: Data? = crop(XCUIScreen.main.screenshot(), to: area)
        let attachment: XCTAttachment
        if let data {
            attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        } else {
            attachment = XCTAttachment(screenshot: window.screenshot())
        }
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        shots.append(["id": "\(group)-\(id)", "group": groupTitle, "title": title, "status": "ok", "name": name])
        print("REVIEW-SHOT \(group)-\(id) \(title)")
    }

    private func crop(_ screenshot: XCUIScreenshot, to area: CGRect) -> Data? {
        let image: NSImage = screenshot.image
        guard image.size.width > 0, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale: CGFloat = CGFloat(cgImage.width) / image.size.width
        let wanted = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale)
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let pixels: CGRect = wanted.integral.intersection(bounds)
        guard !pixels.isNull, pixels.width > 10, pixels.height > 10, let part = cgImage.cropping(to: pixels) else { return nil }
        return NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:])
    }

    // MARK: Moving around

    private func find(_ identifier: String, timeout wait: TimeInterval? = nil) -> XCUIElement? {
        app.assertForeground()
        let element: XCUIElement = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        return element.waitForExistence(timeout: wait ?? timeout) ? element : nil
    }

    private func exists(_ identifier: String) -> Bool {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists
    }

    private func findPrefix(_ prefix: String, timeout wait: TimeInterval? = nil) -> XCUIElement? {
        app.assertForeground()
        let element: XCUIElement = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .firstMatch
        return element.waitForExistence(timeout: wait ?? timeout) ? element : nil
    }

    /// File > Import Folder…, then the folder by its path.
    private func choose(_ folder: URL) -> Bool {
        app.assertForeground()
        app.typeKey("i", modifierFlags: [.command, .shift])
        let panel = app.dialogs["open-panel"]
        guard panel.waitForExistence(timeout: timeout) else {
            note("the folder panel did not open for \(folder.lastPathComponent)")
            return false
        }
        app.typeKey("g", modifierFlags: [.command, .shift])
        let pathField = app.sheets.firstMatch.textFields.firstMatch
        guard pathField.waitForExistence(timeout: timeout) else {
            note("no path field for \(folder.lastPathComponent)")
            return false
        }
        pathField.click()
        pathField.typeKey("a", modifierFlags: .command)
        pathField.typeText(folder.path)
        pathField.typeKey(.return, modifierFlags: [])
        settle(0.8)
        let titles: [String] = [localized("Import Folder…"), "Import Folder…", "导入文件夹…"]
        for title in titles {
            let button: XCUIElement = panel.buttons[title]
            if button.exists {
                button.click()
                return true
            }
        }
        app.typeKey(.return, modifierFlags: [])
        return true
    }

    private func importAndWait(_ folder: URL) -> Bool {
        let before: String = finishedLabel()
        guard choose(folder) else { return false }
        return waitForFinish(after: before, seconds: 180)
    }

    private func finishedLabel() -> String {
        find("import.finished", timeout: 10)?.label ?? ""
    }

    @discardableResult
    private func waitForFinish(after before: String, seconds: TimeInterval) -> Bool {
        guard let probe = find("import.finished", timeout: 10) else {
            note("no import.finished probe")
            return false
        }
        let finished = NSPredicate(format: "label != %@", before)
        let result = XCTWaiter.wait(for: [expectation(for: finished, evaluatedWith: probe)], timeout: seconds)
        note("waited for an import to finish: \(result == .completed ? "finished" : "timed out") (\(probe.label))")
        return result == .completed
    }

    private func photoCount() -> Int {
        guard let count = find("library.photoCount", timeout: 10) else { return -1 }
        let raw: String = count.value as? String ?? count.label
        return Int(raw.filter { $0.isNumber }) ?? -1
    }

    private func openSettings() -> XCUIElement? {
        guard find("sidebar.library", timeout: 20) != nil else { return nil }
        app.typeKey(",", modifierFlags: .command)
        guard find("settings.page", timeout: 20) != nil else {
            note("Settings did not open")
            return nil
        }
        return app.windows.containing(.any, identifier: "settings.page").firstMatch
    }

    /// Scrolls the Settings page until the control shows.
    private func scrollTo(_ identifier: String) -> XCUIElement? {
        let page = find("settings.page", timeout: 5)
        let element: XCUIElement = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        for _ in 0..<14 {
            if element.exists && element.isHittable { return element }
            page?.scroll(byDeltaX: 0, deltaY: -250)
            settle(0.4)
        }
        return element.exists ? element : nil
    }

    private func replace(_ field: XCUIElement, with text: String) {
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Window > Zoom, so the window fills the CI Mac's small screen.
    private func zoomWindow() {
        let bar: XCUIElementQuery = app.menuBars.menuBarItems
        let titles: [String] = [localized("Window"), "Window", "窗口"]
        guard let menu = titles.map({ (title: String) -> XCUIElement in bar[title] }).first(where: { (item: XCUIElement) -> Bool in item.exists }) else { return }
        menu.click()
        let zooms: [String] = [localized("Zoom"), "Zoom", "缩放"]
        guard let zoom = zooms.map({ (title: String) -> XCUIElement in menu.menuItems[title] }).first(where: { (item: XCUIElement) -> Bool in item.exists }) else {
            app.typeKey(.escape, modifierFlags: [])
            return
        }
        zoom.click()
        settle(1.2)
    }

    // MARK: The app's own words

    private func localized(_ key: String) -> String {
        Self.table(for: language)[key] ?? key
    }

    private static var tables: [String: [String: String]] = [:]

    private static func table(for language: String) -> [String: String] {
        if let table = tables[language] { return table }
        var products: URL = Bundle(for: MomentsReviewUITests.self).bundleURL
        for _ in 0..<4 { products = products.deletingLastPathComponent() }
        let folder: URL = products.appendingPathComponent("Moments.app/Contents/Resources/\(language).lproj", isDirectory: true)
        var table: [String: String] = [:]
        let url: URL = folder.appendingPathComponent("Localizable.strings")
        if let entries = NSDictionary(contentsOf: url) as? [String: String] {
            table.merge(entries) { (_: String, new: String) -> String in new }
        }
        tables[language] = table
        return table
    }
}
