// Changes the hosted Mac's own Apple Photos library between the Mac
// checklist's launches of Moments: synthetic photos only, on a throwaway VM.
// Usage: photos_tool <state.json> <setup|while-closed|delete-and-add|list>
import AppKit
import Foundation
import Photos

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let stateURL = URL(fileURLWithPath: args[1])
let command = args[2]
let albumTitle = "Synthetic Checklist Album"
func say(_ s: String) { print("PHOTOS-TOOL \(command): \(s)") }

var state = (try? JSONSerialization.jsonObject(with: Data(contentsOf: stateURL))) as? [String: String] ?? [:]
func save() { try! JSONSerialization.data(withJSONObject: state, options: .sortedKeys).write(to: stateURL) }

let sem = DispatchSemaphore(value: 0)
var status = PHAuthorizationStatus.notDetermined
PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in status = s; sem.signal() }
_ = sem.wait(timeout: .now() + 20)
guard status == .authorized else { say("no access (\(status.rawValue))"); exit(3) }

var serial = 0
func makeJPEG(_ label: String) -> URL {
    serial += 1
    let size = NSSize(width: 1200, height: 800)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor(calibratedHue: CGFloat(label.hashValue & 0xff) / 255, saturation: 0.4, brightness: 0.85, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    NSAttributedString(string: label, attributes: [.font: NSFont.boldSystemFont(ofSize: 90), .foregroundColor: NSColor.black])
        .draw(at: NSPoint(x: 60, y: 340))
    image.unlockFocus()
    let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
    let url = stateURL.deletingLastPathComponent().appendingPathComponent("photos-tool-\(label).jpg")
    try! rep.representation(using: .jpeg, properties: [:])!.write(to: url)
    return url
}

func album() -> PHAssetCollection? {
    let options = PHFetchOptions()
    options.predicate = NSPredicate(format: "title == %@", albumTitle)
    return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
}

/// Adds photos, each to the album or not, and remembers their identifiers.
func add(_ labels: [String], toAlbum: Bool, day: Int) {
    try! PHPhotoLibrary.shared().performChangesAndWait {
        var placeholders: [PHObjectPlaceholder] = []
        for (offset, label) in labels.enumerated() {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: makeJPEG(label), options: nil)
            request.creationDate = Date(timeIntervalSince1970: 1_000_000_000 + Double(day * 86_400 + offset * 3_600))
            request.location = CLLocation(latitude: 0.001 * Double(offset + 1), longitude: 0.001)
            placeholders.append(request.placeholderForCreatedAsset!)
            state[label] = request.placeholderForCreatedAsset!.localIdentifier
        }
        if toAlbum {
            if let existing = album() {
                PHAssetCollectionChangeRequest(for: existing)!.addAssets(placeholders as NSArray)
            } else {
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle).addAssets(placeholders as NSArray)
            }
        }
    }
    save()
    say("added \(labels.joined(separator: ", ")) \(toAlbum ? "to the album" : "outside the album")")
}

func list() {
    let all = PHAsset.fetchAssets(with: nil)
    let inAlbum = album().map { PHAsset.fetchAssets(in: $0, options: nil).count } ?? 0
    say("library has \(all.count) photos, the album \(inAlbum)")
}

switch command {
case "setup":
    add(["a1", "a2", "a3"], toAlbum: true, day: 1)
case "while-closed":
    add(["a4", "a5"], toAlbum: true, day: 2)
    add(["o1"], toAlbum: false, day: 3)
case "delete-and-add":
    // macOS asks to confirm a delete; the workflow clicks Delete meanwhile.
    let ids = [state["a1"]!]
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    do {
        try PHPhotoLibrary.shared().performChangesAndWait {
            PHAssetChangeRequest.deleteAssets(assets)
        }
        say("deleted a1")
    } catch {
        say("delete failed: \(error)")
        exit(4)
    }
    add(["a6"], toAlbum: true, day: 4)
case "cloud-check":
    // Can this Mac turn each photo's cloud identifier back into its local one?
    let labels = state.keys.sorted()
    let locals = labels.compactMap { state[$0] }
    let toCloud = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: locals)
    var clouds: [PHCloudIdentifier] = []
    for label in labels {
        guard let local = state[label], let mapping = toCloud[local] else { continue }
        switch mapping {
        case .success(let cloud):
            clouds.append(cloud)
            say("\(label): cloud identifier ok")
        case .failure(let error):
            say("\(label): no cloud identifier (\(error.localizedDescription))")
        }
    }
    let back = PHPhotoLibrary.shared().localIdentifierMappings(for: clouds)
    var ok = 0
    for (_, mapping) in back {
        switch mapping {
        case .success: ok += 1
        case .failure(let error): say("back to local failed: \(error.localizedDescription)")
        }
    }
    say("\(ok) of \(clouds.count) cloud identifiers map back to a local one")
default:
    break
}
list()
