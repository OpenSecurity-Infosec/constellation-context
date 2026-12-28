import AppKit

/// Whoever decides what a drop on a target means.
@MainActor
protocol DropTaker: AnyObject {
    /// Whether this drag is for a rule right now. Asked on every move and a
    /// few times a second while it is held still, so ⌥ counts at any moment.
    func takes(_ drag: any NSDraggingInfo, at target: DropTarget) -> Bool
    /// It moved away, or Esc was pressed: nothing may stay behind.
    func left(_ target: DropTarget)
    func letGo(_ target: DropTarget)
    /// The drag is over, wherever it went.
    func ended(_ target: DropTarget)
}

/// Lies over a table, or a page of code, and is there for drags only: clicks
/// go through it. A drag that no rule is for goes on to the view that would
/// have had it without this one, in every step, and that view does what it
/// always did.
@MainActor
final class DropTarget: NSView {
    weak var taker: (any DropTaker)?
    /// Who has the drag instead.
    private(set) weak var other: NSView?
    /// A rule has it.
    private(set) var isTaken = false

    init(_ types: [NSPasteboard.PasteboardType], taker: any DropTaker) {
        self.taker = taker
        super.init(frame: .zero)
        registerForDraggedTypes(types)
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        end(nil)
        return follow(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { follow(sender) }

    private func follow(_ drag: any NSDraggingInfo) -> NSDragOperation {
        if drag.draggingSourceOperationMask.contains(.copy), taker?.takes(drag, at: self) == true {
            other?.draggingExited(drag)
            other = nil
            isTaken = true
            return .copy
        }
        if isTaken {
            isTaken = false
            taker?.left(self)
        }
        if let other { return other.draggingUpdated(drag) }
        other = below(drag)
        return other?.draggingEntered(drag) ?? []
    }

    /// The next view up that wants what is dragged, as AppKit would find it.
    private func below(_ drag: any NSDraggingInfo) -> NSView? {
        var view = superview
        while let one = view {
            if !(one is DropTarget), drag.draggingPasteboard.availableType(from: one.registeredDraggedTypes) != nil { return one }
            view = one.superview
        }
        return nil
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        other?.draggingExited(sender)
        end(sender)
    }

    private func end(_ drag: (any NSDraggingInfo)?) {
        other = nil
        guard isTaken else { return }
        isTaken = false
        taker?.left(self)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // The last look: ⌥ or a photo that turned out to be none.
        _ = follow(sender)
        return isTaken || other?.prepareForDragOperation(sender) ?? false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isTaken else { return other?.performDragOperation(sender) ?? false }
        isTaken = false
        taker?.letGo(self)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        other?.concludeDragOperation(sender)
        other = nil
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        other?.draggingEnded(sender)
        end(sender)
        taker?.ended(self)
    }

    override func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?) { other?.updateDraggingItemsForDrag(sender) }
}
