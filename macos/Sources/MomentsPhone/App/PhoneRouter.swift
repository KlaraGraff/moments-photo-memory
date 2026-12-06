import Foundation
import MomentsCore
import Observation

/// A page pushed onto a tab's stack.
enum PhoneRoute: Hashable {
    /// The reading page of a chapter.
    case chapter(String)
    /// The photo page; `memoryID` names the memory to show first, as a
    /// notification about it opens it.
    case photo(String, memoryID: String?)
}

/// Which tab shows, what each tab has pushed, and the settings sheet. Links
/// from notifications and launch arguments go through `open(_:in:)`, which
/// finds the chapter around a photo or a memory; a link the library cannot
/// place yet waits until the next build of the chapters.
@MainActor
@Observable
final class PhoneRouter {
    var tab: PhoneTab = .recent
    var recentPath: [PhoneRoute] = []
    var chaptersPath: [PhoneRoute] = []
    var momentsPath: [PhoneRoute] = []
    var isShowingSettings = false
    /// A link that could not be placed yet.
    private(set) var pending: PageLink?

    /// Opens a link on the Chapters tab: the chapter, then the photo when
    /// the link names one. Returns false and keeps the link when the
    /// chapters built so far do not hold it.
    @discardableResult
    func open(_ link: PageLink, in shelf: ChapterShelf) -> Bool {
        guard let path: [PhoneRoute] = Self.path(to: link, in: shelf) else {
            pending = link
            return false
        }
        pending = nil
        isShowingSettings = false
        tab = .chapters
        chaptersPath = path
        return true
    }

    /// Keeps a link until there is a shelf to place it in.
    func hold(_ link: PageLink) {
        pending = link
    }

    /// Tries the waiting link again, after the chapters were built again.
    func retryPending(in shelf: ChapterShelf) {
        guard let pending else { return }
        open(pending, in: shelf)
    }

    func showSettings() {
        isShowingSettings = true
    }

    static func path(to link: PageLink, in shelf: ChapterShelf) -> [PhoneRoute]? {
        switch link {
        case .chapter(let chapterID):
            guard shelf.chapter(id: chapterID) != nil else { return nil }
            return [.chapter(chapterID)]
        case .photo(let photoID):
            guard let chapterID = shelf.chapterID(containingPhoto: photoID) else { return nil }
            return [.chapter(chapterID), .photo(photoID, memoryID: nil)]
        case .memory(let memoryID):
            guard let photoID = shelf.photoID(ofMemory: memoryID),
                  let chapterID = shelf.chapterID(containingPhoto: photoID) else { return nil }
            return [.chapter(chapterID), .photo(photoID, memoryID: memoryID)]
        }
    }
}
