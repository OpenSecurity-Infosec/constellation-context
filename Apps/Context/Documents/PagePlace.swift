import Foundation
import Observation

/// Where a PDF is scrolled to. The page and the panel beside it share it: the
/// panel follows the page that is shown, and can ask for another one.
@MainActor
@Observable
final class PagePlace {
    /// The page in the middle of the pane, from 1.
    private(set) var number = 1
    private(set) var count = 0
    /// The panel asks for this one. The pane goes there and clears it.
    var wanted: Int?
    /// While a part of a page is being circled, what lies over the pages.
    var ground: PageGround?

    @ObservationIgnored private var stack = PageStack([], scale: 1)
    /// What the pane shows, in the measures of the whole stack.
    @ObservationIgnored private var shown = CGRect.zero
    @ObservationIgnored private var width: CGFloat = 0

    func moved(_ stack: PageStack, shown: CGRect, width: CGFloat) {
        (self.stack, self.shown, self.width) = (stack, shown, width)
        if count != stack.frames.count { count = stack.frames.count }
        let now = stack.number(at: shown.midY)
        if now != number { number = now }
        ground?.moved()
    }

    /// Another file: from its first page.
    func reset() {
        (number, wanted) = (1, nil)
        ground?.onGone()
    }

    // MARK: - From the pane to a page and back

    var scale: CGFloat { stack.scale }

    /// Where a page is in the pane, from its top left.
    func frame(ofPage number: Int) -> CGRect? {
        guard stack.frames.indices.contains(number - 1) else { return nil }
        let page = stack.frames[number - 1]
        return CGRect(x: (width - page.width) / 2 - shown.minX, y: page.minY - shown.minY, width: page.width, height: page.height)
    }

    func page(at y: CGFloat) -> Int { stack.number(at: y + shown.minY) }
}
