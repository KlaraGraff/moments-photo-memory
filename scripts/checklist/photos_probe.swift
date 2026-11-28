// Checks whether this hosted Mac can use PhotoKit at all: authorization,
// a system photo library, and adding one synthetic photo to a new album.
// Synthetic data only. Usage: photos_probe <scratch-folder>
import AppKit
import Foundation
import Photos

setvbuf(stdout, nil, _IONBF, 0)
let scratch = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory())
func say(_ s: String) { print("PHOTOS-PROBE \(s)") }

say("status-readWrite=\(PHPhotoLibrary.authorizationStatus(for: .readWrite).rawValue) status-addOnly=\(PHPhotoLibrary.authorizationStatus(for: .addOnly).rawValue)")
let sem = DispatchSemaphore(value: 0)
var granted = PHAuthorizationStatus.notDetermined
PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in granted = s; sem.signal() }
if sem.wait(timeout: .now() + 20) == .timedOut { say("request-timed-out"); exit(3) }
say("requested=\(granted.rawValue) (3=authorized,4=limited,2=denied)")
guard granted == .authorized || granted == .limited else { exit(4) }

let before = PHAsset.fetchAssets(with: nil).count
say("assets-before=\(before)")

// A small synthetic JPEG.
let image = NSImage(size: NSSize(width: 64, height: 48))
image.lockFocus(); NSColor(calibratedRed: 0.4, green: 0.6, blue: 0.8, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 64, height: 48).fill(); image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
let file = scratch.appendingPathComponent("probe.jpg")
try! rep.representation(using: .jpeg, properties: [:])!.write(to: file)

var albumID: String?
var assetID: String?
do {
    try PHPhotoLibrary.shared().performChangesAndWait {
        let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "Synthetic probe album")
        let asset = PHAssetCreationRequest.forAsset()
        asset.addResource(with: .photo, fileURL: file, options: nil)
        asset.creationDate = Date(timeIntervalSince1970: 1_600_000_000)
        album.addAssets([asset.placeholderForCreatedAsset!] as NSArray)
        albumID = album.placeholderForCreatedAssetCollection.localIdentifier
        assetID = asset.placeholderForCreatedAsset?.localIdentifier
    }
    say("created album=\(albumID ?? "-") asset=\(assetID ?? "-")")
} catch {
    say("create-failed \((error as NSError).domain) \((error as NSError).code) \(error.localizedDescription)")
    exit(5)
}
say("assets-after=\(PHAsset.fetchAssets(with: nil).count)")
let token = PHPhotoLibrary.shared().currentChangeToken
say("change-token=\(String(describing: token).prefix(60))")
if let assetID {
    let cloud = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: [assetID])
    say("cloud-mapping=\(cloud.map { "\($0.value)" })")
}
