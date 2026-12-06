import SwiftUI

/// The iPhone app. It shares everything below the screens with the Mac app
/// (`MomentsCore` and the files listed in `macos/ios-shared-sources.txt`);
/// only the screens in `macos/Sources/MomentsPhone` are its own.
@main
struct MomentsPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            PhoneRootView()
        }
    }
}
