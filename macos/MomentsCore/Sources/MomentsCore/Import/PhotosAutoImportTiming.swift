import Foundation

/// When Moments adds the photos waiting in Apple Photos by itself.
///
/// iCloud often brings photos down one at a time, so Moments waits until
/// Photos has been quiet for a minute and adds them together, but never
/// later than five minutes after the first one was found, so a long sync
/// still shows photos as it goes. It also leaves the first seconds after
/// launch to the opening page, and starts only once the person has not
/// clicked, scrolled or typed for ten seconds, so nothing moves under their
/// hands. Pure arithmetic on times, shared with the iPhone and checked on
/// Linux.
public struct PhotosAutoImportTiming: Equatable, Sendable {
    /// How long Photos has to be quiet after its last change.
    public var quiet: TimeInterval
    /// The longest a found photo waits for Photos to be quiet.
    public var longestWait: TimeInterval
    /// How long the person has not touched Moments.
    public var idle: TimeInterval
    /// Time left to the opening page after launch.
    public var afterLaunch: TimeInterval
    /// How long "Added N new photos" stays in the status bar.
    public var resultShownFor: TimeInterval

    public init(
        quiet: TimeInterval = 60,
        longestWait: TimeInterval = 300,
        idle: TimeInterval = 10,
        afterLaunch: TimeInterval = 6,
        resultShownFor: TimeInterval = 10
    ) {
        self.quiet = quiet
        self.longestWait = longestWait
        self.idle = idle
        self.afterLaunch = afterLaunch
        self.resultShownFor = resultShownFor
    }

    /// No waiting at all, for tests; the result stays a minute.
    public static let immediate = PhotosAutoImportTiming(quiet: 0, longestWait: 0, idle: 0, afterLaunch: 0, resultShownFor: 60)

    /// The earliest moment to start adding the waiting photos, or `nil` when
    /// nothing waits.
    ///
    /// - Parameters:
    ///   - waitingSince: when the first photo still waiting was found.
    ///   - lastChange: Photos' last change while Moments was open; `nil` for
    ///     photos found at launch, which do not wait for Photos to be quiet.
    ///   - lastInput: the person's last click, scroll or key press.
    ///   - launchedAt: when Moments opened.
    public func start(waitingSince: Date?, lastChange: Date?, lastInput: Date?, launchedAt: Date) -> Date? {
        guard let waitingSince else { return nil }
        var start = waitingSince
        if let lastChange {
            let quietAgain = lastChange.addingTimeInterval(quiet)
            let deadline = waitingSince.addingTimeInterval(longestWait)
            start = max(start, min(quietAgain, deadline))
        }
        start = max(start, launchedAt.addingTimeInterval(afterLaunch))
        if let lastInput {
            start = max(start, lastInput.addingTimeInterval(idle))
        }
        return start
    }
}
