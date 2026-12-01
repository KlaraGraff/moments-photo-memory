import MomentsCore
import SwiftUI

/// A long stay on the Chapters shelf: like a trip's card, marked "Long
/// stay", with its weeks drawn small at the side and the trips made from
/// it listed under it, each opening its own chapter.
struct LongStayCard: View {
    let stay: LongStayChapter
    let covers: [MediaItem]
    let companions: [PeopleStripEntry]
    /// Ask whether a stay photographed like a trip was one.
    let asksAboutTravel: Bool
    let onOpen: () -> Void
    let onOpenOuting: (String) -> Void
    let onAnswer: (LongStayAnswer) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }
    private var trip: TimelineTrip { stay.trip }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                content(printScale: 0.8, showsWeeks: true)
                content(printScale: 0.8, showsWeeks: false)
                content(printScale: 0.62, showsWeeks: false)
            }
            if asksAboutTravel && stay.looksLikeTravel {
                LongStayAskBar(onAnswer: onAnswer)
            }
            if !stay.outings.isEmpty {
                outings
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: 880, alignment: .leading)
        .background(Paper.raised, in: shape)
        .contentShape(shape)
        .onTapGesture(perform: onOpen)
        .shadow(color: Paper.shadow.opacity(isHovering ? 0.07 : 0.04), radius: 1, y: 1)
        .shadow(color: Paper.shadow.opacity(isHovering ? 0.08 : 0.03), radius: isHovering ? 12 : 6, y: isHovering ? 4 : 2)
        .onHover { (hovering: Bool) in
            withAnimation(Motion.animation(Motion.settle, reduceMotion: reduceMotion)) { isHovering = hovering }
        }
        .help(String(localized: "Open this long stay"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(TripText.name(trip)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityIdentifier("trips.card.\(stay.id)")
    }

    private func content(printScale: CGFloat, showsWeeks: Bool) -> some View {
        HStack(alignment: .top, spacing: 22 * printScale) {
            TripPrints(covers: covers, lifted: isHovering, scale: printScale)
                .frame(width: 262 * printScale, height: 186 * printScale)

            VStack(alignment: .leading, spacing: 7) {
                dates
                Text(TripText.name(trip))
                    .font(.system(size: 22, weight: .medium, design: .serif))
                    .foregroundStyle(Paper.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.bottom, 4)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .stroke(Paper.rule, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                            .frame(height: 1)
                    }
                    .accessibilityIdentifier("trips.card.name.\(stay.id)")
                if !trip.cityNames.isEmpty {
                    Text(trip.cityNames.joined(separator: " → "))
                        .font(.subheadline)
                        .foregroundStyle(Paper.ink)
                        .lineLimit(2)
                }
                Text(TripText.counts(trip))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Paper.muted)
                    .lineLimit(1)
                CompanionFaces(entries: companions)
                    .padding(.top, 1)
            }
            .padding(.top, 4)
            .frame(minWidth: 210, idealWidth: 230, maxWidth: .infinity, alignment: .leading)

            if showsWeeks {
                LongStayWeeksChart(weeks: stay.weeks)
                    .frame(width: 200, height: 148 * printScale / 0.8)
            }
        }
    }

    private var dates: some View {
        HStack(spacing: 6) {
            Label(String(localized: "Long stay"), systemImage: "house")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(Paper.accent)
            if let span = TripText.dateSpan(trip, locale: locale) {
                Text(verbatim: "·")
                Text(TripText.dateLine(span: span, trip: trip))
            }
        }
        .font(.footnote)
        .foregroundStyle(Paper.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    /// The trips made from the stay, newest first, each opening its own chapter.
    private var outings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "While living in \(stay.placeName) you went to"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Paper.muted)
            ForEach(stay.outings) { (outing: LongStayOuting) in
                LongStayOutingRow(outing: outing) { onOpenOuting(outing.id) }
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .top) {
            Rectangle()
                .stroke(Paper.rule, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                .frame(height: 1)
        }
    }
}

/// One trip made from a long stay, on the stay's card.
private struct LongStayOutingRow: View {
    let outing: LongStayOuting
    let onOpen: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(outing.name)
                    .font(.system(.callout, design: .serif).weight(.medium))
                    .foregroundStyle(Paper.ink)
                    .lineLimit(1)
                Text(LongStayText.outingLine(outing, locale: locale))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Paper.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onOpen) {
                Label(String(localized: "Open"), systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabelStyle())
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("trips.stay.outing.\(outing.id)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Paper.well.opacity(0.7), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}

/// A trip made from the long stay, between the stay's days: a click opens it.
struct LongStayOutingLine: View {
    let outing: LongStayOuting
    let onOpen: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "arrow.up.right")
                    .foregroundStyle(Paper.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(outing.name)
                        .font(.system(.body, design: .serif).weight(.medium))
                        .foregroundStyle(Paper.ink)
                    Text(verbatim: "\(LongStayText.outingLine(outing, locale: locale)) · \(String(localized: "Own chapter"))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Paper.muted)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 640, alignment: .leading)
            .background(Paper.well.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Open"))
        .accessibilityIdentifier("trips.stay.line.\(outing.id)")
    }
}

/// "Was this one trip?" for a stay photographed like one; answered once
/// for all stays like it.
private struct LongStayAskBar: View {
    let onAnswer: (LongStayAnswer) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(String(localized: "I sorted this as a long stay: photos almost every day, many a day, so it may also have been one long trip. Right?"))
                .foregroundStyle(Paper.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(String(localized: "Yes, a long stay")) { onAnswer(.stay) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("trips.stay.answer.stay")
            Button(String(localized: "It was one trip")) { onAnswer(.trip) }
                .accessibilityIdentifier("trips.stay.answer.trip")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Paper.rule))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trips.stay.ask")
    }
}

/// The stay week by week: a bar for the days with photos, dark in the
/// weeks with an outing, and the months underneath.
struct LongStayWeeksChart: View {
    let weeks: [LongStayLayout.Week]
    @Environment(\.locale) private var locale

    /// The first week of each month, with the month's short name.
    private var monthMarks: [(index: Int, label: String)] {
        let calendar = Calendar.current
        var marks: [(index: Int, label: String)] = []
        var previous: Int?
        for (index, week) in weeks.enumerated() {
            let month: Int = calendar.component(.month, from: week.start)
            if month != previous {
                marks.append((index: index, label: week.start.formatted(.dateTime.month(.abbreviated).locale(locale))))
            }
            previous = month
        }
        return marks
    }

    var body: some View {
        let count: Int = max(weeks.count, 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { (proxy: GeometryProxy) in
                let gap: CGFloat = count > 30 ? 1 : 2
                let width: CGFloat = max((proxy.size.width - gap * CGFloat(count - 1)) / CGFloat(count), 1)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .bottom, spacing: gap) {
                        ForEach(Array(weeks.enumerated()), id: \.offset) { (entry: (offset: Int, element: LongStayLayout.Week)) in
                            RoundedRectangle(cornerRadius: min(width / 2, 2), style: .continuous)
                                .fill(Self.colour(of: entry.element))
                                .frame(width: width, height: Self.height(of: entry.element, in: proxy.size.height - 16))
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    ZStack(alignment: .topLeading) {
                        ForEach(monthMarks, id: \.index) { (mark: (index: Int, label: String)) in
                            Text(mark.label)
                                .font(.caption2)
                                .foregroundStyle(Paper.muted)
                                .fixedSize()
                                .offset(x: CGFloat(mark.index) * (width + gap))
                        }
                    }
                    .frame(height: 12, alignment: .topLeading)
                }
            }
            Text(String(localized: "Days with photos each week · dark is an outing"))
                .font(.caption2)
                .foregroundStyle(Paper.muted)
                .lineLimit(2)
        }
        .padding(14)
        .background(Paper.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private static func colour(of week: LongStayLayout.Week) -> Color {
        if week.hasOuting { return Paper.accent }
        if week.photoDays == 0 { return Paper.rule.opacity(0.6) }
        return Paper.accent.opacity(0.25 + 0.35 * Double(week.photoDays) / 7)
    }

    private static func height(of week: LongStayLayout.Week, in height: CGFloat) -> CGFloat {
        if week.hasOuting { return max(4, height) }
        if week.photoDays == 0 { return 2 }
        return max(4, height * CGFloat(week.photoDays) / 7)
    }
}

/// A label with its icon after the title, like "Open ›".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.title
            configuration.icon.imageScale(.small)
        }
    }
}

enum LongStayText {
    /// "Oct 10 – 11, 2026 · 2 days · 48 photos"
    static func outingLine(_ outing: LongStayOuting, locale: Locale, calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if let start = outing.startDate {
            let end: Date = max(start, outing.endDate ?? start)
            let formatter = DateIntervalFormatter()
            formatter.locale = locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            parts.append(formatter.string(from: start, to: end))
            let days: Int = LongStayLayout.dayCount(from: start, to: end, calendar: calendar)
            parts.append(String(localized: "\(days) days"))
        }
        parts.append(String(localized: "\(outing.photoCount) photos"))
        return parts.joined(separator: " · ")
    }

    /// "14 days with photos · 88 photos", for a month of a long stay.
    static func monthLine(days: Int, photos: Int) -> String {
        "\(String(localized: "\(days) days with photos")) · \(String(localized: "\(photos) photos"))"
    }
}
