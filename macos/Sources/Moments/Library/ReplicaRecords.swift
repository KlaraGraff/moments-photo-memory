import Foundation
import MomentsCore
import SwiftData

/// One photo as plain values: what the pages read from a photo, read once
/// off the main thread by `PhotoReplica`. Each field reads as the model
/// property it is named after (the tests hold them equal photo by photo).
///
/// The large data is left out on purpose: where the original is, the face
/// crops and features. A page that shows or compares those fetches that
/// one photo's model when it does.
struct PhotoRecord: Sendable, Equatable {
    // Identity and state.
    let id: String
    let kindRaw: String
    let title: String
    let width: Int
    let height: Int
    let duration: Double?
    let isScreenshot: Bool
    let updatedAt: Date
    let deletedAt: Date?

    // Time.
    let captureDate: Date?
    /// `userCorrectedCaptureDateUTC ?? captureDate`.
    let effectiveCaptureDate: Date?
    let localDayKey: String?
    let dateWasCorrected: Bool

    // Place.
    let latitude: Double?
    let longitude: Double?
    /// The id of the photo's place (`place?.id`).
    let placeID: String?
    /// This Mac's own name for the photo's place, as typed.
    let placeOverrideName: String?
    let effectivePlaceName: String?
    let displayPlaceName: String?
    let namedPlace: String?

    // Chapter.
    let tripID: String?
    /// The id of the trip the photo's trip relationship points at
    /// (`trip?.id`), which a trip's own list of photos follows.
    let tripRelationID: String?

    // From the photo's other rows.
    /// This Mac's person marked it a favorite.
    let isFavorite: Bool
    /// A memory under it has text.
    let hasWrittenMemory: Bool

    // Stacks.
    let perceptualHash: String?

    // Where it came from and whose it is.
    /// `MediaItem.sourceRaw`: folder, Apple Photos, a partner's share.
    let sourceRaw: String
    /// Who added it; nil is this Mac's person.
    let ownerAccountID: String?

    // The capture's own time zone, for its local day and time.
    let timeZoneIdentifier: String?
    let localTimeZoneOffsetMinutes: Int?

    /// The ids of its tags (`mediaTags` → `tag?.id`), sorted.
    let tagIDs: [String]

    /// The photo's place and its parents (the ones its names come from), so
    /// a renamed place reaches every photo under it.
    let placeRows: [PersistentIdentifier]
    /// The other rows it was read with: its own place overrides, its
    /// places' overrides, its favorites, its memories, its tag links and
    /// their tags. A save to any of them makes it stale (a tag only when
    /// deleted: a rename changes the tag table, not the photo). A set: a
    /// to-many relationship lists its rows in no fixed order, and two reads
    /// of one photo must be equal.
    let relatedRows: Set<PersistentIdentifier>

    var isDeleted: Bool { deletedAt != nil }

    var kind: MediaKind { MediaKind(rawValue: kindRaw) ?? .photo }

    /// The day a day memory of this photo is written under.
    var dayKey: String? {
        PhotoNoteDay.key(localDayKey: localDayKey, dateWasCorrected: dateWasCorrected, effectiveCaptureDate: effectiveCaptureDate)
    }

    init(_ item: MediaItem) {
        var places: [PersistentIdentifier: PlaceNamesRead] = [:]
        self.init(item, places: &places)
    }

    /// The same, taking what the photo's place gives from `places` when
    /// that place was read already (in this read), and adding it otherwise.
    /// Each relation is walked once.
    init(_ item: MediaItem, places: inout [PersistentIdentifier: PlaceNamesRead]) {
        id = item.id
        kindRaw = item.kindRaw
        title = item.title
        width = item.width
        height = item.height
        duration = item.duration
        isScreenshot = item.isScreenshot
        updatedAt = item.updatedAt
        deletedAt = item.deletedAt

        let captured: Date? = item.captureDate
        let corrected: Date? = item.userCorrectedCaptureDateUTC
        captureDate = captured
        effectiveCaptureDate = corrected ?? captured
        localDayKey = item.localDayKey
        dateWasCorrected = corrected != nil

        latitude = item.latitude
        longitude = item.longitude
        tripID = item.tripID
        tripRelationID = item.trip?.id
        perceptualHash = item.perceptualHash
        sourceRaw = item.sourceRaw
        ownerAccountID = item.ownerAccountID
        timeZoneIdentifier = item.timeZoneIdentifier
        localTimeZoneOffsetMinutes = item.localTimeZoneOffsetMinutes

        var related: Set<PersistentIdentifier> = []
        let links: [MediaTag] = item.mediaTags
        var tags: [String] = []
        for link in links {
            related.insert(link.persistentModelID)
            // The tag too: a tag deleted leaves the photo without it.
            if let tag = link.tag {
                related.insert(tag.persistentModelID)
                tags.append(tag.id)
            }
        }
        tagIDs = tags.sorted()
        let overrides: [PlaceOverride] = item.placeOverrides
        for row in overrides { related.insert(row.persistentModelID) }
        let local: PlaceOverride? = overrides.first { (row: PlaceOverride) -> Bool in row.accountID == MomentsAccount.localID }
        placeOverrideName = local?.nameOverride
        let typed: String? = local?.nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let override: String? = typed?.isEmpty == false ? typed : nil

        let favorites: [Favorite] = item.favorites
        for row in favorites { related.insert(row.persistentModelID) }
        isFavorite = favorites.first { (row: Favorite) -> Bool in row.accountID == MomentsAccount.localID }?.isFavorite ?? false

        let memories: [Memory] = item.memories
        var written = false
        for memory in memories {
            related.insert(memory.persistentModelID)
            if !written, !memory.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { written = true }
        }
        hasWrittenMemory = written

        var placeNames: PlaceNamesRead?
        if let place = item.place {
            let row: PersistentIdentifier = place.persistentModelID
            if let known = places[row] {
                placeNames = known
            } else {
                let read = PlaceNamesRead(place)
                places[row] = read
                placeNames = read
            }
        }
        placeID = placeNames?.id
        effectivePlaceName = override ?? placeNames?.name
        displayPlaceName = override ?? placeNames?.displayName
        namedPlace = override ?? placeNames?.resolvedName
        placeRows = placeNames?.rows ?? []
        related.formUnion(placeNames?.overrideRows ?? [])
        relatedRows = related
    }
}

/// What a photo's names take from its place, the same for every photo
/// there: read once per place in a read, not once per photo, so a full
/// read does not walk each place's parents and overrides again for each of
/// its photos. The arrays and strings are shared by those photos' records.
struct PlaceNamesRead: Sendable, Equatable {
    let id: String
    let name: String
    let displayName: String
    let resolvedName: String?
    /// The place and its parents (the ones its names come from).
    let rows: [PersistentIdentifier]
    /// Their overrides (a renamed place).
    let overrideRows: [PersistentIdentifier]

    init(_ place: Place) {
        id = place.id
        name = place.name
        displayName = place.displayName
        resolvedName = PlaceDisplayName.resolvedName(of: place)
        var rows: [PersistentIdentifier] = []
        var overrides: [PersistentIdentifier] = []
        var current: Place? = place
        // The same depth `PlaceDisplayName` walks; a place's own override
        // (a renamed place) names it too.
        while let candidate = current, rows.count < 5 {
            rows.append(candidate.persistentModelID)
            for row in candidate.overrides { overrides.append(row.persistentModelID) }
            current = candidate.parent
        }
        self.rows = rows
        overrideRows = overrides
    }
}

/// One memory as plain values. The pages read a photo's memories through
/// the photo's own relationship (`MediaItem.memories`), so `photoID` and
/// `photoRow` are the photo that relationship links it to; a memory linked
/// to none has nil.
struct MemoryRecord: Sendable, Equatable {
    let id: String
    let photoID: String?
    /// The row of that photo: two rows can share a string id (a live photo
    /// and a deleted copy), and each lists its own memories.
    let photoRow: PersistentIdentifier?
    let text: String
    let authorRaw: String
    /// Written by the person using this Mac (`Memory.isOwn`).
    let isOwn: Bool
    let createdAt: Date
    let updatedAt: Date

    init(_ memory: Memory) {
        id = memory.id
        let photo: MediaItem? = memory.mediaItem
        photoID = photo?.id
        photoRow = photo?.persistentModelID
        text = memory.text
        authorRaw = memory.authorRaw
        isOwn = memory.isOwn
        createdAt = memory.createdAt
        updatedAt = memory.updatedAt
    }
}

/// One face as plain values: who it is and where it sits, without its crop
/// or its features (fetched only when a face is shown or compared).
struct FaceRecord: Sendable, Equatable {
    let facts: FaceFacts
    let rectX: Double
    let rectY: Double
    let rectWidth: Double
    let rectHeight: Double
    /// Comma-separated ids of the people this face was said not to be.
    let rejectedPersonIDs: String
    let createdAt: Date
    let updatedAt: Date

    var id: String { facts.id }
    var mediaID: String { facts.mediaID }

    init(_ face: FaceObservation) {
        facts = FaceFacts(
            id: face.id,
            mediaID: face.mediaID,
            personID: face.personID,
            clusterID: face.clusterID,
            confirmed: face.confirmed,
            assignmentSource: face.assignmentSource,
            quality: face.quality
        )
        rectX = face.rectX
        rectY = face.rectY
        rectWidth = face.rectWidth
        rectHeight = face.rectHeight
        rejectedPersonIDs = face.rejectedPersonIDs
        createdAt = face.createdAt
        updatedAt = face.updatedAt
    }
}

/// One place as plain values, with the names the pages show for it. A
/// small table: every place is read again when any place, or any place
/// override (a rename), is saved.
struct PlaceRecord: Sendable, Equatable {
    let id: String
    let name: String
    let kindRaw: String
    /// The id of the place it sits in (`parent?.id`).
    let parentID: String?
    let latitude: Double?
    let longitude: Double?
    /// `Place.correctedName`: this person's rename of it.
    let correctedName: String?
    /// `PlaceDisplayName.ownName(of:)`: that rename, else a real name of its
    /// own; nil for a placeholder.
    let ownName: String?
    /// `PlaceDisplayName.resolvedName(of:)`: its own name, else its closest
    /// named parent's.
    fileprivate(set) var resolvedName: String?
    /// `Place.displayName`.
    fileprivate(set) var displayName: String

    var kind: PlaceKind { PlaceKind(rawValue: kindRaw) ?? .spot }

    /// Without the names its parents give it: `placeTable` fills those in
    /// once every place is read.
    fileprivate init(_ place: Place, correctedName: String?) {
        id = place.id
        name = place.name
        kindRaw = place.kindRaw
        parentID = place.parent?.id
        latitude = place.latitude
        longitude = place.longitude
        self.correctedName = correctedName
        ownName = PlaceDisplayName.ownName(name: place.name, placeID: place.id, correctedName: correctedName)
        resolvedName = nil
        displayName = ""
    }

    /// Every place, by id, from the models and this person's renames of
    /// them (`correctedNames`, by the place's row). The names a place takes
    /// from its parents are worked out on the table, walking up as far as
    /// `PlaceDisplayName.namingPlace(of:)` does. Two rows sharing an id
    /// give one entry, either of them.
    static func placeTable(
        _ places: [Place],
        correctedNames: [PersistentIdentifier: String]
    ) -> [String: PlaceRecord] {
        var byRow: [PersistentIdentifier: PlaceRecord] = [:]
        var parentRow: [PersistentIdentifier: PersistentIdentifier] = [:]
        byRow.reserveCapacity(places.count)
        for place in places {
            let row: PersistentIdentifier = place.persistentModelID
            byRow[row] = PlaceRecord(place, correctedName: correctedNames[row])
            if let parent = place.parent { parentRow[row] = parent.persistentModelID }
        }
        let unknown: String = String(localized: "Unknown place")
        var table: [String: PlaceRecord] = [:]
        table.reserveCapacity(byRow.count)
        for (row, record) in byRow {
            var named: String?
            var current: PersistentIdentifier? = row
            var depth = 0
            while let candidate = current, let place = byRow[candidate], depth < 4 {
                if let own = place.ownName {
                    named = own
                    break
                }
                current = parentRow[candidate]
                depth += 1
            }
            var finished: PlaceRecord = record
            finished.resolvedName = named
            finished.displayName = named ?? unknown
            table[record.id] = finished
        }
        return table
    }
}

/// One chapter as plain values: what pages show and filter it by. A small
/// table, read again whole when any chapter is saved.
struct TripRecord: Sendable, Equatable {
    let id: String
    let name: String
    /// `Trip.effectiveName`: this person's name for it, else its own.
    let effectiveName: String
    let startDate: Date?
    let endDate: Date?
    let suggestionStatusRaw: String?
    let updatedAt: Date

    init(_ trip: Trip) {
        id = trip.id
        name = trip.name
        effectiveName = trip.effectiveName
        startDate = trip.startDate
        endDate = trip.endDate
        suggestionStatusRaw = trip.suggestionStatusRaw
        updatedAt = trip.updatedAt
    }
}

/// One tag as plain values. A small table, read again whole when any tag is
/// saved.
struct TagRecord: Sendable, Equatable {
    let id: String
    let normalizedName: String
    let displayName: String

    init(_ tag: Tag) {
        id = tag.id
        normalizedName = tag.normalizedName
        displayName = tag.displayName
    }
}

/// The small tables, each read whole: places, chapters and tags. A nil
/// table was not read.
struct SmallTablesRead: Sendable {
    var places: [String: PlaceRecord]?
    var trips: [String: TripRecord]?
    var tags: [String: TagRecord]?
    var failed = false
}
