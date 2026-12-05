import SwiftUI

/// Apple Photos in the window's import status bar: an import running (also
/// one Moments started by itself for new photos), how it ended once the
/// import sheet is closed, new photos found in Photos that wait for a click
/// (also those added while Moments was closed), photos deleted in Photos, and
/// photos found again after the library moved to another Mac. Each line uses
/// the folder import's own row style.
struct PhotosImportStatusRows: View {
    @Environment(PhotosImportController.self) private var photos

    /// Whether there is anything to show, so an empty bar takes no room.
    /// New photos Moments adds by itself are not shown here but in
    /// `AutomaticPhotosImportBar`.
    static func hasContent(_ photos: PhotosImportController) -> Bool {
        (photos.state == .importing && !photos.isAutomaticImport)
            || (photos.showsResult && !AutomaticPhotosImportBar.showsResult(photos))
            || showsNewPhotos(photos)
            || photos.showsMissingNotice
            || photos.relinkedCount > 0
    }

    /// New photos wait for a click only when they do not come in by
    /// themselves (turned off in the import sheet, or an automatic import
    /// was stopped).
    private static func showsNewPhotos(_ photos: PhotosImportController) -> Bool {
        !photos.pendingNewAssetIdentifiers.isEmpty && !photos.isRunning && !photos.addsNewPhotosByItself
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if photos.state == .importing, !photos.isAutomaticImport {
                row {
                    if let fraction = photos.progress.fraction {
                        ProgressView(value: fraction)
                            .frame(width: 120)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(photos.progress.message)
                        .lineLimit(1)
                    Text("\(photos.progress.completed)/\(photos.progress.total)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Paper.muted)
                    Button("Cancel") { photos.cancel() }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("photosImport.cancel")
                }
                .accessibilityIdentifier("photosImport.progress")
            } else if photos.showsResult, !AutomaticPhotosImportBar.showsResult(photos) {
                row {
                    switch photos.state {
                    case .finished:
                        if let summary = photos.summary {
                            Text(String(localized: "\(summary.importedCount) imported · \(summary.skippedCount) already present"))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    case .cancelled:
                        Text(photos.progress.message)
                            .lineLimit(1)
                        Button("Resume") { photos.retry() }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("photosImport.resume")
                    case .failed(let message):
                        Text(message)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                            .help(message)
                        Button("Try Again") { photos.retry() }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("photosImport.retry")
                    default:
                        EmptyView()
                    }
                    closeButton("photosImport.result.close") { photos.dismissResult() }
                }
                .accessibilityIdentifier("photosImport.result")
            }
            if Self.showsNewPhotos(photos) {
                row {
                    Text(String(localized: "\(photos.pendingNewAssetIdentifiers.count) new photos in Apple Photos"))
                        .monospacedDigit()
                        .lineLimit(1)
                    Button("Import new photos") { photos.importPendingChanges() }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("photosImport.importNew")
                }
                .accessibilityIdentifier("photosImport.newPhotos")
            }
            if photos.showsMissingNotice {
                row {
                    Text(String(localized: "\(photos.missingAssetCount) photos are no longer in Apple Photos"))
                        .monospacedDigit()
                        .lineLimit(1)
                    closeButton("photosImport.missing.close") { photos.dismissMissingNotice() }
                }
                .accessibilityIdentifier("photosImport.missing")
            }
            if photos.relinkedCount > 0 {
                row {
                    Text(String(localized: "Found \(photos.relinkedCount) photos again in Apple Photos"))
                        .monospacedDigit()
                        .lineLimit(1)
                    closeButton("photosImport.relinked.close") { photos.dismissRelinked() }
                }
                .accessibilityIdentifier("photosImport.relinked")
            }
        }
    }

    /// One line: the Apple Photos mark, then what it says.
    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle")
                .foregroundStyle(Paper.muted)
                .accessibilityHidden(true)
            content()
        }
        .font(.caption)
        .accessibilityElement(children: .contain)
    }

    private func closeButton(_ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .imageScale(.small)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Paper.muted)
        .help(String(localized: "Close"))
        .accessibilityLabel(String(localized: "Close"))
        .accessibilityIdentifier(identifier)
    }
}

/// New photos Moments adds from Apple Photos by itself: one line floating
/// over the bottom of the page while they come in, then how many came in,
/// gone by itself. It floats rather than taking a row above the photos: a
/// row that comes and goes by itself would move the photos under the
/// person's eyes, and each time lay the whole Library out again (seconds
/// with 50,000 photos). A stopped or failed one stays in the status rows,
/// with its Resume or Try Again.
struct AutomaticPhotosImportBar: View {
    @Environment(PhotosImportController.self) private var photos

    static func showsResult(_ photos: PhotosImportController) -> Bool {
        photos.isAutomaticImport && photos.showsResult && photos.state == .finished
    }

    var body: some View {
        if photos.isAutomaticImport, photos.state == .importing {
            bar {
                ProgressView(value: photos.progress.fraction ?? 0)
                    .frame(width: 80)
                Text(String(localized: "Adding \(photos.automaticImportCount) new photos from Apple Photos"))
                    .monospacedDigit()
                    .lineLimit(1)
                Button("Cancel") { photos.cancel() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("photosImport.cancel")
            }
            .accessibilityIdentifier("photosImport.progress")
        } else if Self.showsResult(photos), let summary = photos.summary {
            bar {
                Text(String(localized: "Added \(summary.importedCount) new photos"))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .accessibilityIdentifier("photosImport.result")
        }
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle")
                .foregroundStyle(Paper.muted)
                .accessibilityHidden(true)
            content()
        }
        .font(.caption)
        .foregroundStyle(Paper.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .paperFloatingPanel(cornerRadius: 10)
        .accessibilityElement(children: .contain)
    }
}
