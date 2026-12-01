import Foundation

/// What the people surfaces (the Library's row of faces, the faces on a
/// chapter, a person's heading) need from one face, as plain values. The app
/// reads these once per changed face, so building the people of a 50,000
/// photo library never reads a SwiftData property and can run off the main
/// thread.
public struct FaceFacts: Sendable, Equatable {
    public var id: String
    public var mediaID: String
    public var personID: String?
    public var clusterID: String?
    public var confirmed: Bool
    /// "user" for an explicit confirmation, "auto" for a machine suggestion.
    public var assignmentSource: String
    public var quality: Double

    public init(
        id: String,
        mediaID: String,
        personID: String? = nil,
        clusterID: String? = nil,
        confirmed: Bool = false,
        assignmentSource: String = "auto",
        quality: Double = 0
    ) {
        self.id = id
        self.mediaID = mediaID
        self.personID = personID
        self.clusterID = clusterID
        self.confirmed = confirmed
        self.assignmentSource = assignmentSource
        self.quality = quality
    }

    /// A face the user said is this person; it stands for them before any
    /// sharper face the machine found.
    public var isUserConfirmed: Bool { confirmed && assignmentSource == "user" }
}

/// One person, or one unnamed group of faces, with the photos they are in
/// and the face that stands for them.
public struct PeopleFaceEntry: Sendable, Equatable, Identifiable {
    /// "person.<id>" or "cluster.<id>".
    public let id: String
    public let personID: String?
    public let clusterID: String?
    /// `nil` for a group nobody has named yet.
    public let name: String?
    public let coverFaceID: String?
    public let mediaIDs: Set<String>

    public var photoCount: Int { mediaIDs.count }

    public init(id: String, personID: String?, clusterID: String?, name: String?, coverFaceID: String?, mediaIDs: Set<String>) {
        self.id = id
        self.personID = personID
        self.clusterID = clusterID
        self.name = name
        self.coverFaceID = coverFaceID
        self.mediaIDs = mediaIDs
    }
}

/// Every face of the library grouped once by person and by unnamed group,
/// counting only faces in photos that are shown (live, not screen images).
/// The row of faces, the faces on each chapter and a person's heading are
/// all read from it, so a page that opens does not sort tens of thousands of
/// faces again.
///
/// Built from plain values, so it can be built off the main thread. Names
/// and picked key faces are not part of it: they change without any face
/// changing and are passed to each query.
public struct PeopleFaceIndex: Sendable {
    /// Faces of a person or a group: where they are in `faces` and the photos
    /// they are in.
    struct Group: Sendable {
        var faces: [Int] = []
        var photos: Set<String> = []
        /// The face that stands for the group when no key face is picked.
        var best: Int?
    }

    /// The faces counted, in the order given (earlier wins a tie for the
    /// best face, as `max(by:)` keeps the first of equal faces).
    let faces: [FaceFacts]
    /// By person id: faces with a person.
    let people: [String: Group]
    /// By cluster id: faces without a person in a group that is not loose.
    let clusters: [String: Group]
    /// Each shown photo's counted faces, by position in `faces`.
    let facesByPhoto: [String: [Int]]
    /// Face id → "person.<id>" or "cluster.<id>", to check a key face is
    /// still one of its group's faces.
    let keyOfFace: [String: String]

    /// The empty library.
    public init() {
        faces = []
        people = [:]
        clusters = [:]
        facesByPhoto = [:]
        keyOfFace = [:]
    }

    /// `faces` in a stable order (the app passes them sorted by id), and the
    /// photos that count: live photos that are not screen images.
    public init(faces all: [FaceFacts], shownPhotoIDs: Set<String>) {
        var kept: [FaceFacts] = []
        kept.reserveCapacity(all.count)
        var people: [String: Group] = [:]
        var clusters: [String: Group] = [:]
        var facesByPhoto: [String: [Int]] = [:]
        var keyOfFace: [String: String] = [:]
        for face in all {
            guard shownPhotoIDs.contains(face.mediaID) else { continue }
            let index: Int = kept.count
            if let personID = face.personID {
                kept.append(face)
                Self.add(index, face: face, to: &people[personID, default: Group()], among: kept)
                keyOfFace[face.id] = "person." + personID
            } else if let clusterID = face.clusterID, !clusterID.hasPrefix("loose-") {
                kept.append(face)
                Self.add(index, face: face, to: &clusters[clusterID, default: Group()], among: kept)
                keyOfFace[face.id] = "cluster." + clusterID
            } else {
                continue
            }
            facesByPhoto[face.mediaID, default: []].append(index)
        }
        self.faces = kept
        self.people = people
        self.clusters = clusters
        self.facesByPhoto = facesByPhoto
        self.keyOfFace = keyOfFace
    }

    private static func add(_ index: Int, face: FaceFacts, to group: inout Group, among faces: [FaceFacts]) {
        group.faces.append(index)
        group.photos.insert(face.mediaID)
        if let best = group.best {
            if isBetter(face, than: faces[best]) { group.best = index }
        } else {
            group.best = index
        }
    }

    /// A user-confirmed face first, then the sharper one. Strictly better
    /// only, so of equal faces the earlier one stays.
    static func isBetter(_ face: FaceFacts, than other: FaceFacts) -> Bool {
        let left: Bool = face.isUserConfirmed
        let right: Bool = other.isUserConfirmed
        if left != right { return left }
        return face.quality > other.quality
    }

    /// The face that stands for a person or group: the picked key face while
    /// it is still one of theirs, else the best one.
    func cover(of group: Group, key: String, keyFaceID: String?) -> String? {
        if let keyFaceID, keyOfFace[keyFaceID] == key { return keyFaceID }
        return group.best.map { (index: Int) -> String in faces[index].id }
    }

    /// The row of faces: the named people first, most photos first (then by
    /// name), then every unnamed group with at least `minimumGroupFaces`
    /// faces in at least `minimumUnnamedPhotos` photos, largest first.
    /// `names` holds the shown people with a name (not hidden, not blank);
    /// `keyFaces` the picked key face by person id or "cluster.<id>".
    public func row(
        names: [String: String],
        keyFaces: [String: String],
        minimumGroupFaces: Int,
        minimumUnnamedPhotos: Int
    ) -> [PeopleFaceEntry] {
        var named: [PeopleFaceEntry] = []
        for (personID, group) in people {
            guard let name = names[personID] else { continue }
            let key: String = "person." + personID
            named.append(PeopleFaceEntry(
                id: key,
                personID: personID,
                clusterID: nil,
                name: name,
                coverFaceID: cover(of: group, key: key, keyFaceID: keyFaces[personID]),
                mediaIDs: group.photos
            ))
        }
        named.sort { (left: PeopleFaceEntry, right: PeopleFaceEntry) -> Bool in
            if left.photoCount != right.photoCount { return left.photoCount > right.photoCount }
            let order: ComparisonResult = (left.name ?? "").localizedStandardCompare(right.name ?? "")
            if order != .orderedSame { return order == .orderedAscending }
            return left.id < right.id
        }
        var unnamed: [PeopleFaceEntry] = []
        for (clusterID, group) in clusters where Self.asks(group, minimumGroupFaces: minimumGroupFaces, minimumUnnamedPhotos: minimumUnnamedPhotos) {
            let key: String = "cluster." + clusterID
            unnamed.append(PeopleFaceEntry(
                id: key,
                personID: nil,
                clusterID: clusterID,
                name: nil,
                coverFaceID: cover(of: group, key: key, keyFaceID: keyFaces[key]),
                mediaIDs: group.photos
            ))
        }
        unnamed.sort(by: Self.byPhotoCount)
        return named + unnamed
    }

    /// Who was there, for each set of photos (a chapter's, by its id): the
    /// named people first, then the unnamed groups the row asks about, most
    /// photos in the set first, at most `limit` each. A person shows the face
    /// that stands for them everywhere, not the best one of that set. Sets
    /// with nobody are left out.
    public func companions(
        in sets: [String: Set<String>],
        names: [String: String],
        keyFaces: [String: String],
        limit: Int,
        minimumGroupFaces: Int,
        minimumUnnamedPhotos: Int
    ) -> [String: [PeopleFaceEntry]] {
        guard !sets.isEmpty, limit > 0 else { return [:] }
        var asked: Set<String> = []
        for (clusterID, group) in clusters where Self.asks(group, minimumGroupFaces: minimumGroupFaces, minimumUnnamedPhotos: minimumUnnamedPhotos) {
            asked.insert(clusterID)
        }
        // The face standing for each key, worked out once for every set.
        var covers: [String: String?] = [:]
        var result: [String: [PeopleFaceEntry]] = [:]
        for (setID, ids) in sets {
            var photosByKey: [String: Set<String>] = [:]
            for id in ids {
                guard let indices = facesByPhoto[id] else { continue }
                for index in indices {
                    let face: FaceFacts = faces[index]
                    if let personID = face.personID {
                        guard names[personID] != nil else { continue }
                        photosByKey["person." + personID, default: []].insert(id)
                    } else if let clusterID = face.clusterID, asked.contains(clusterID) {
                        photosByKey["cluster." + clusterID, default: []].insert(id)
                    }
                }
            }
            guard !photosByKey.isEmpty else { continue }
            var named: [PeopleFaceEntry] = []
            var unnamed: [PeopleFaceEntry] = []
            for (key, photos) in photosByKey {
                if key.hasPrefix("person.") {
                    let personID = String(key.dropFirst("person.".count))
                    let coverID: String? = covers[key] ?? people[personID].flatMap { (group: Group) -> String? in
                        cover(of: group, key: key, keyFaceID: keyFaces[personID])
                    }
                    covers[key] = coverID
                    named.append(PeopleFaceEntry(id: key, personID: personID, clusterID: nil, name: names[personID], coverFaceID: coverID, mediaIDs: photos))
                } else {
                    let clusterID = String(key.dropFirst("cluster.".count))
                    // Chapters show an unnamed group's best face, as they
                    // always have.
                    let coverID: String? = covers[key] ?? clusters[clusterID].flatMap { (group: Group) -> String? in
                        cover(of: group, key: key, keyFaceID: nil)
                    }
                    covers[key] = coverID
                    unnamed.append(PeopleFaceEntry(id: key, personID: nil, clusterID: clusterID, name: nil, coverFaceID: coverID, mediaIDs: photos))
                }
            }
            named.sort(by: Self.byPhotoCount)
            unnamed.sort(by: Self.byPhotoCount)
            result[setID] = Array((named + unnamed).prefix(limit))
        }
        return result
    }

    /// The counted faces of a person, or of an unnamed group, by face id.
    public func faceIDs(personID: String) -> [String] {
        (people[personID]?.faces ?? []).map { (index: Int) -> String in faces[index].id }
    }

    public func faceIDs(clusterID: String) -> [String] {
        (clusters[clusterID]?.faces ?? []).map { (index: Int) -> String in faces[index].id }
    }

    /// The photos a person or an unnamed group is in.
    public func photoIDs(personID: String) -> Set<String> { people[personID]?.photos ?? [] }
    public func photoIDs(clusterID: String) -> Set<String> { clusters[clusterID]?.photos ?? [] }

    /// The face that stands for a person (`keyFaceID`: the one picked for
    /// them, if any), or `nil` when none of theirs is counted.
    public func coverFaceID(personID: String, keyFaceID: String?) -> String? {
        guard let group = people[personID] else { return nil }
        return cover(of: group, key: "person." + personID, keyFaceID: keyFaceID)
    }

    /// The same for an unnamed group; `keyFaceID` is the one picked under
    /// "cluster.<id>".
    public func coverFaceID(clusterID: String, keyFaceID: String?) -> String? {
        guard let group = clusters[clusterID] else { return nil }
        return cover(of: group, key: "cluster." + clusterID, keyFaceID: keyFaceID)
    }

    static func asks(_ group: Group, minimumGroupFaces: Int, minimumUnnamedPhotos: Int) -> Bool {
        group.faces.count >= minimumGroupFaces && group.photos.count >= minimumUnnamedPhotos
    }

    static func byPhotoCount(_ left: PeopleFaceEntry, _ right: PeopleFaceEntry) -> Bool {
        if left.photoCount != right.photoCount { return left.photoCount > right.photoCount }
        return left.id < right.id
    }
}
