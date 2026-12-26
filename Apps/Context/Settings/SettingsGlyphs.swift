import SwiftUI

/// The small sketched icons beside rows on the settings pages: a 16 by 16
/// grid, 1.4 line, round ends, drawn at 18 like the header tiles.
enum SettingsGlyph: Sendable {
    case document, search, pencil, clock, star

    fileprivate func path() -> Path {
        var p = Path()
        switch self {
        case .document:
            p.move(to: CGPoint(x: 4, y: 2)); p.addLine(to: CGPoint(x: 10, y: 2)); p.addLine(to: CGPoint(x: 13, y: 5))
            p.addLine(to: CGPoint(x: 13, y: 14)); p.addLine(to: CGPoint(x: 4, y: 14)); p.closeSubpath()
            p.move(to: CGPoint(x: 6.5, y: 8)); p.addLine(to: CGPoint(x: 10.5, y: 8))
            p.move(to: CGPoint(x: 6.5, y: 11)); p.addLine(to: CGPoint(x: 10.5, y: 11))
        case .search:
            p.addEllipse(in: CGRect(x: 2, y: 2, width: 10, height: 10))
            p.move(to: CGPoint(x: 10.7, y: 10.7)); p.addLine(to: CGPoint(x: 14, y: 14))
        case .pencil:
            p.move(to: CGPoint(x: 3, y: 13)); p.addLine(to: CGPoint(x: 3.8, y: 10)); p.addLine(to: CGPoint(x: 11, y: 2.8))
            p.addLine(to: CGPoint(x: 13.2, y: 5)); p.addLine(to: CGPoint(x: 6, y: 12.2)); p.closeSubpath()
        case .clock:
            p.addEllipse(in: CGRect(x: 2, y: 2, width: 12, height: 12))
            p.move(to: CGPoint(x: 8, y: 4.8)); p.addLine(to: CGPoint(x: 8, y: 8)); p.addLine(to: CGPoint(x: 10.2, y: 9.5))
        case .star:
            p.move(to: CGPoint(x: 8, y: 1.8)); p.addLine(to: CGPoint(x: 9.7, y: 5.7)); p.addLine(to: CGPoint(x: 13.9, y: 6.1))
            p.addLine(to: CGPoint(x: 10.7, y: 8.9)); p.addLine(to: CGPoint(x: 11.65, y: 13)); p.addLine(to: CGPoint(x: 8, y: 10.85))
            p.addLine(to: CGPoint(x: 4.35, y: 13)); p.addLine(to: CGPoint(x: 5.3, y: 8.9)); p.addLine(to: CGPoint(x: 2.1, y: 6.1))
            p.addLine(to: CGPoint(x: 6.3, y: 5.7)); p.closeSubpath()
        }
        return p
    }
}

struct SettingsGlyphShape: View {
    var glyph: SettingsGlyph
    var color: Color

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 16
            let path = glyph.path().applying(CGAffineTransform(scaleX: scale, y: scale))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4 * scale, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}
