import Foundation
import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// The store reads faces without their embeddings and crops; the few that
/// are compared or drawn are read by id, and a face that has gone is simply
/// not found.
@MainActor
final class FaceBlobsTests: XCTestCase {
    /// Held for the whole test: a ModelContext whose container is released crashes.
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    func testListedPropertiesAreEveryFieldButTheEmbeddingAndCrop() throws {
        let schema = Schema([FaceObservation.self])
        let entity: Schema.Entity = try XCTUnwrap(schema.entities.first { $0.name == "FaceObservation" })
        let names: Set<String> = Set(entity.attributes.map(\.name))
        XCTAssertTrue(names.contains("embedding"))
        XCTAssertTrue(names.contains("cropData"))
        XCTAssertEqual(
            FaceBlobs.listedProperties.count, names.count - 2,
            "A new face field the store or a view reads belongs in FaceBlobs.listedProperties"
        )
    }

    func testEmbeddingsAndCropsAreReadByIDAndAGoneFaceIsNotFound() throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        for index in 0..<450 {
            context.insert(Self.face(id: "f\(index)", photo: "p\(index)", personID: nil, vector: [Float(index), 1], crop: Data([UInt8(index % 256), 7])))
        }
        try context.save()

        let wanted: [String] = (0..<430).map { "f\($0)" } + ["f2", "nobody"]
        let embeddings: [String: Data] = FaceBlobs.embeddings(of: wanted, container: container)
        XCTAssertEqual(embeddings.count, 430)
        XCTAssertEqual(embeddings["f429"].flatMap(FaceBlobs.vector), [429, 1])
        XCTAssertEqual(FaceBlobs.crop(of: "f300", container: container), Data([UInt8(300 % 256), 7]))
        XCTAssertNil(FaceBlobs.crop(of: "nobody", container: container))

        // Deleted elsewhere: not found, and nothing crashes.
        let other = ModelContext(container)
        let gone: FaceObservation = try XCTUnwrap(try other.fetch(FetchDescriptor<FaceObservation>(predicate: #Predicate { $0.id == "f5" })).first)
        other.delete(gone)
        try other.save()
        XCTAssertNil(FaceBlobs.embeddings(of: ["f5"], container: container)["f5"])
        XCTAssertNil(FaceBlobs.crop(of: "f5", container: container))
    }

    func testPersonCentresMatchTheFullFacesTheyUsedToBeBuiltFrom() throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        var vectors: [String: [[Float]]] = [:]
        for person in ["anna", "ben"] {
            context.insert(Person(id: person, name: person.capitalized))
            for index in 0..<6 {
                let vector: [Float] = person == "anna" ? [1, Float(index) * 0.1, 0] : [0, 1, Float(index) * 0.2]
                vectors[person, default: []].append(vector)
                context.insert(Self.face(id: "\(person)-\(index)", photo: "\(person)-photo-\(index)", personID: person, vector: vector, crop: Data([1])))
                context.insert(MediaItem(id: "\(person)-photo-\(index)"))
            }
        }
        try context.save()
        let store = LibraryStore()
        store.start(context: context)

        let index: LibraryStore.PersonFaceIndex = store.personFaceIndex()
        for person in ["anna", "ben"] {
            let expected: [Double] = FaceSuggestions.centre(of: vectors[person] ?? [])
            let centre: [Double] = try XCTUnwrap(index.centres[person])
            XCTAssertEqual(centre.count, expected.count)
            for (got, want) in zip(centre, expected) { XCTAssertEqual(got, want, accuracy: 1e-9) }
            XCTAssertEqual(index.photoCounts[person], 6)
        }
        // The store's faces still carry every field it reads.
        let face: FaceObservation = try XCTUnwrap(store.face(id: "ben-3"))
        XCTAssertEqual(face.personID, "ben")
        XCTAssertEqual(face.mediaID, "ben-photo-3")
        XCTAssertEqual(face.assignmentSource, "user")
    }

    private static func face(id: String, photo: String, personID: String?, vector: [Float], crop: Data) -> FaceObservation {
        let embedding: Data = vector.withUnsafeBufferPointer { (buffer: UnsafeBufferPointer<Float>) -> Data in Data(buffer: buffer) }
        return FaceObservation(
            id: id,
            mediaID: photo,
            rect: (0.1, 0.1, 0.2, 0.2),
            embedding: embedding,
            cropData: crop,
            quality: 0.8,
            personID: personID,
            confirmed: personID != nil,
            assignmentSource: personID != nil ? "user" : "auto"
        )
    }
}
