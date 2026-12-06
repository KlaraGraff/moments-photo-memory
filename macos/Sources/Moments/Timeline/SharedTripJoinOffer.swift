import SwiftUI

/// On a trip the other person shared, this person's own photos of the same
/// days, and one click to add them. "No thanks" stops offering these photos.
struct SharedTripJoinOffer: View {
    let tripID: String
    let count: Int
    let onJoin: () -> Void
    let onDecline: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .foregroundStyle(Paper.accent)
                .accessibilityHidden(true)
            Text(String(localized: "You took \(count) photos these days too"))
                .font(.caption)
                .foregroundStyle(Paper.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(String(localized: "Move them here"), action: onJoin)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("trips.join.add.\(tripID)")
            Button(String(localized: "No thanks"), action: onDecline)
                .controlSize(.small)
                .accessibilityIdentifier("trips.join.decline.\(tripID)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Paper.well, in: RoundedRectangle(cornerRadius: PaperRadius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trips.join.\(tripID)")
    }
}
