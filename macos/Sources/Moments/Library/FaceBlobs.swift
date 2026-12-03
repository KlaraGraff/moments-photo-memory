import Foundation
import SwiftData

/// A face's two large fields, its embedding and its crop, read only when
/// something needs them. The library store keeps every face but reads them
/// without these two (`listedProperties`), so opening a large library does
/// not pull every crop into memory; the few that are drawn or compared are
/// read here, a batch at a time, in a context of their own.
///
/// A context of their own because the store's faces are partly read: asking
/// one of them for a field it was read without reads that one row again,
/// and a row deleted meanwhile cannot be read at all. A fetch here simply
/// finds no row for a face that has gone.
enum FaceBlobs {
    /// Every field the store reads for a face: all but `embedding` and
    /// `cropData`. A new field added to `FaceObservation` that the store or a
    /// view reads belongs here too.
    static let listedProperties: [PartialKeyPath<FaceObservation>] = [
        \.id, \.mediaID, \.rectX, \.rectY, \.rectWidth, \.rectHeight,
        \.quality, \.personID, \.clusterID, \.confirmed, \.rejectedPersonIDs,
        \.assignmentSource, \.createdAt, \.updatedAt,
    ]

    /// Face ID → its stored embedding, for the faces that are still there.
    static func embeddings<S: Sequence>(of faceIDs: S, container: ModelContainer) -> [String: Data] where S.Element == String {
        let context = ModelContext(container)
        var result: [String: Data] = [:]
        for chunk in ChunkedFetch.chunks(faceIDs) {
            var descriptor = FetchDescriptor<FaceObservation>(predicate: #Predicate { chunk.contains($0.id) })
            descriptor.propertiesToFetch = [\.id, \.embedding]
            let found: [FaceObservation] = (try? context.fetch(descriptor)) ?? []
            for face in found { result[face.id] = face.embedding }
        }
        return result
    }

    /// One face's crop, or nil when the face is gone.
    static func crop(of faceID: String, container: ModelContainer) -> Data? {
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<FaceObservation>(predicate: #Predicate { $0.id == faceID })
        descriptor.propertiesToFetch = [\.id, \.cropData]
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first?.cropData
    }

    /// The embedding as numbers, or nil when it is empty or not whole floats.
    static func vector(_ data: Data) -> [Float]? {
        guard !data.isEmpty, data.count % MemoryLayout<Float>.size == 0 else { return nil }
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> [Float] in Array(buffer.bindMemory(to: Float.self)) }
    }
}
