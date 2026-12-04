import Foundation
import MomentsCore

// Apart from MapPhotoSource.swift (Mac only): the footprints and the places
// view model, which the iPhone app shares, build these facts too.
extension MapPhotoFacts {
    /// From the photo's model: the fallback while its record waits to be read.
    init(item: MediaItem) {
        self.init(id: item.id, date: item.effectiveCaptureDate, latitude: item.latitude, longitude: item.longitude)
    }

    /// From the photo's record, which any thread can read.
    init(record: PhotoRecord) {
        self.init(id: record.id, date: record.effectiveCaptureDate, latitude: record.latitude, longitude: record.longitude)
    }
}
