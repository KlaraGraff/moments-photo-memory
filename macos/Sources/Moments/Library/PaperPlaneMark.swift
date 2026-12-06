import MomentsCore
import SwiftUI

/// The app icon's paper plane at the top of the first-launch screen.
///
/// When the screen appears, the dotted trail writes itself on toward the plane
/// while the plane glides the last little way into place (about a second,
/// once; see `PaperPlaneIntro`). With Reduce Motion it is drawn still. Either
/// way it ends on exactly the icon's artwork.
struct PaperPlaneMark: View {
    var side: CGFloat = 112

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?
    @State private var finished = false

    /// The icon's light background and ink (`AppIcon.icon`).
    // design-allow: color-literal 图标原画的颜色，必须和 App 图标一致
    private static let paper = Color(red: 0.949, green: 0.925, blue: 0.890)
    // design-allow: color-literal 图标原画的颜色，必须和 App 图标一致
    private static let ink = Color(red: 0.129, green: 0.102, blue: 0.086)

    var body: some View {
        TimelineView(.animation(paused: finished || reduceMotion)) { timeline in
            let frame: PaperPlaneIntro.Frame = PaperPlaneIntro.frame(at: elapsed(at: timeline.date))
            Canvas { context, size in
                Self.draw(frame, in: &context, size: size)
            }
        }
        .frame(width: side, height: side)
        .background(Self.paper)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
        .shadow(color: Paper.shadow.opacity(0.2), radius: 4, y: 2)
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            startedAt = .now
            try? await Task.sleep(for: .seconds(PaperPlaneIntro.duration))
            finished = true
        }
    }

    private func elapsed(at date: Date) -> Double {
        if reduceMotion || finished { return PaperPlaneIntro.duration }
        guard let startedAt else { return 0 }
        return date.timeIntervalSince(startedAt)
    }

    private static func draw(_ frame: PaperPlaneIntro.Frame, in context: inout GraphicsContext, size: CGSize) {
        let unit: CGFloat = size.width / PaperPlaneIntro.canvas
        for (dot, state) in zip(PaperPlaneIntro.dots, frame.dots) where state.scale > 0 {
            let radius: CGFloat = dot.radius * state.scale * unit
            let rect = CGRect(x: dot.x * unit - radius, y: dot.y * unit - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(ink.opacity(state.opacity)))
        }
        var plane = context
        plane.opacity = frame.planeOpacity
        plane.translateBy(x: frame.planeX * unit, y: frame.planeY * unit)
        plane.rotate(by: .degrees(PaperPlaneIntro.heading))
        let scale: CGFloat = PaperPlaneIntro.planeUnit * frame.planeScale * unit
        plane.scaleBy(x: scale, y: scale)
        let box = PaperPlaneIntro.planeImageBox
        plane.draw(Image("PaperPlane"), in: CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
    }
}
