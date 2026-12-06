import SwiftUI

/// The three ways into the app from the approved mock-up (12-03, section 1):
/// Recent, Chapters and Moments, in the system tab bar. Placeholders until
/// their screens arrive (Recent: U5, Chapters: U1, Moments: stage 3).
struct PhoneRootView: View {
    @State private var tab: PhoneTab = .recent

    var body: some View {
        TabView(selection: $tab) {
            ForEach(PhoneTab.allCases) { entry in
                Tab(entry.title, systemImage: entry.symbol, value: entry) {
                    NavigationStack {
                        PhoneTabPlaceholder()
                            .navigationTitle(entry.title)
                    }
                }
                .accessibilityIdentifier(entry.identifier)
            }
        }
    }
}

/// An entry of the tab bar.
enum PhoneTab: String, CaseIterable, Identifiable, Hashable {
    case recent
    case chapters
    case moments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: String(localized: "Recent")
        case .chapters: String(localized: "Chapters")
        case .moments: String(localized: "page.moments", defaultValue: "Moments")
        }
    }

    var symbol: String {
        switch self {
        case .recent: "clock"
        case .chapters: "book.closed"
        case .moments: "square.grid.2x2"
        }
    }

    var identifier: String { "tab.\(rawValue)" }
}

/// Fills a tab until its screen exists.
private struct PhoneTabPlaceholder: View {
    var body: some View {
        ScrollView {
            Spacer(minLength: 0)
        }
    }
}
