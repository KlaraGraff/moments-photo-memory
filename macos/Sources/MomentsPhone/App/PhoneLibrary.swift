import Foundation
import MomentsCore
import SwiftData

/// The iPhone's own library on disk: the same store and models as the Mac
/// (`MomentsPersistence`), in the app's own folder. It is a copy iCloud can
/// always fill again, so it stays out of the phone's backups, and it belongs
/// to one iCloud account: when another account signs in, it is moved aside,
/// never deleted, and a new library starts (`LibraryOwnership`).
@MainActor
struct PhoneLibrary {
    /// The folder holding the store, its companions, its sync state and
    /// any library moved aside (`Backups/`).
    let folder: URL

    var storeURL: URL { folder.appending(path: "Moments.store") }
    /// The account the library belongs to, beside the store. Its name
    /// starts with the store's, so moving the store set aside takes it
    /// along (`MomentsPersistence.backUpStoreSet`).
    var ownerURL: URL { folder.appending(path: "Moments.store-owner") }

    /// The library of this app on this phone.
    static func live() -> PhoneLibrary {
        PhoneLibrary(folder: MomentsPersistence.defaultStoreFolder())
    }

    /// Makes the folder and keeps it out of the phone's backups.
    func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url: URL = folder
        try url.setResourceValues(values)
    }

    var isExcludedFromBackup: Bool {
        (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup ?? false
    }

    /// The account mark the library carries, if any.
    var owner: String? {
        guard let data = try? Data(contentsOf: ownerURL),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    func mark(owner: String) throws {
        try Data(owner.utf8).write(to: ownerURL, options: .atomic)
    }

    /// The sync state of every account, kept beside the store
    /// (`SharingController.stateRoot`). It describes what this library has
    /// sent and fetched, so it moves aside together with the library.
    var syncStateURL: URL { SharingController.stateRoot(storeFolder: folder) }

    /// Carries out the decision before the store opens. Moving aside puts
    /// the store set and the sync state in `Backups/<time>/` beside them, so
    /// the new library fetches everything afresh; returns that folder, or
    /// nil when nothing was there to move.
    @discardableResult
    func apply(_ decision: LibraryOwnership.Decision, now: Date = .now) throws -> URL? {
        switch decision {
        case .keep:
            return nil
        case .adopt(let account):
            try mark(owner: account)
            return nil
        case .moveAside(let account):
            let fileManager = FileManager.default
            let hasStore = fileManager.fileExists(atPath: storeURL.path) || fileManager.fileExists(atPath: ownerURL.path)
            let hasSyncState = fileManager.fileExists(atPath: syncStateURL.path)
            var moved: URL?
            if hasStore || hasSyncState {
                // Takes the store, its companions and the owner mark; makes
                // the folder even when only the sync state is left.
                let backup = try MomentsPersistence.backUpStoreSet(at: storeURL, now: now)
                if hasSyncState {
                    try fileManager.moveItem(at: syncStateURL, to: backup.appending(path: syncStateURL.lastPathComponent, directoryHint: .isDirectory))
                }
                moved = backup
            }
            try mark(owner: account)
            return moved
        }
    }

    /// Opens the store; one SQLite says is damaged is moved aside, never
    /// deleted, and a new one starts (`openWithRecovery`).
    func open() throws -> ModelContainer {
        try MomentsPersistence.openWithRecovery(url: storeURL).container
    }
}
