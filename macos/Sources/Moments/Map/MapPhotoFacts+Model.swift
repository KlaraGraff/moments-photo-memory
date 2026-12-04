import Foundation
import MomentsCore

extension MapPhotoFacts {
    /// From the photo's model: the fallback while its record waits to be read.
    /// Its own file, so the shared code that uses it builds for iOS too.
    init(item: MediaItem) {
        self.init(id: item.id, date: item.effectiveCaptureDate, latitude: item.latitude, longitude: item.longitude)
    }
}
