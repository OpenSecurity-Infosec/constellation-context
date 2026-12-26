import AppKit
import ContextDomain

/// One mark in the ruler: the number of a line with a problem, which has the
/// problem's color. A button for the mouse and for VoiceOver; the keyboard has
/// F8 and the context menu.
@MainActor
final class ProblemMarkView: NSView {
    private(set) var mark: CodeReport.Mark
    var onPress: (CodeReport.Mark) -> Void = { _ in }

    init(_ mark: CodeReport.Mark) {
        self.mark = mark
        super.init(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
    }

    required init?(coder: NSCoder) { nil }

    func set(_ mark: CodeReport.Mark) {
        self.mark = mark
        toolTip = mark.problem.message
    }

    override func mouseDown(with event: NSEvent) { onPress(mark) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { ProblemPopover.spoken(mark) }
    override func accessibilityPerformPress() -> Bool {
        onPress(mark)
        return true
    }
}

/// The tint across the page behind the line of the first problem.
@MainActor
final class ProblemBand: NSView {
    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(.bad).withAlphaComponent(0.1).setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Line numbers beside the text, colored on a line with a problem. The
/// numbers are the file's lines, not the wrapped rows, and they are drawn
/// only for the lines on screen: a million-line file costs the same as ten.
@MainActor
final class LineRuler: NSRulerView {
    private weak var code: CodeExtension?
    private var marks: [ProblemMarkView] = []

    init(scroll: NSScrollView, code: CodeExtension) {
        self.code = code
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = scroll.documentView
        clipsToBounds = true
        ruleThickness = Self.thickness(lines: 1)
        setAccessibilityElement(false)
    }

    required init(coder: NSCoder) { fatalError("not from a nib") }

    private static func font() -> NSFont { .monospacedSystemFont(ofSize: max(9, CodeLook.scaled(14)), weight: .regular) }
    /// From the last digit to the text's own margin.
    private static let gap: CGFloat = 12

    /// Up to three digits it is as wide as on the design, 112 at text size 18,
    /// so the text of most files starts at the same place.
    static func thickness(lines: Int) -> CGFloat {
        let more = max(0, String(lines).count - 3)
        let width = ("0" as NSString).size(withAttributes: [.font: font()]).width
        return (CodeLook.scaled(112) + CGFloat(more) * width).rounded()
    }

    override var isOpaque: Bool { false }

    /// The numbers, the marks and the thickness are drawn again.
    func refresh() {
        guard let code else { return }
        let thickness = Self.thickness(lines: code.lineCount)
        if abs(ruleThickness - thickness) > 0.5 { ruleThickness = thickness }
        layoutMarks()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let code else { return }
        let font = Self.font()
        let error = code.shownProblem.map { code.line(at: $0.at) }
        let warnings = Set(code.model.report.marks.filter { !$0.isError }.map { $0.problem.line - 1 })
        let plain = ContextTheme.color(.tertiary).withAlphaComponent(0.76)
        for row in code.visibleLines() {
            let color = row.line == error ? ContextTheme.color(.bad) : warnings.contains(row.line) ? ContextTheme.color(.warn) : plain
            let text = NSAttributedString(string: String(row.line + 1), attributes: [.font: font, .foregroundColor: color])
            let size = text.size()
            let y = convert(NSPoint(x: 0, y: row.top), from: code.textView).y + (row.height - size.height) / 2
            text.draw(at: NSPoint(x: bounds.width - Self.gap - size.width, y: y))
        }
    }

    private func layoutMarks() {
        guard let code else { return }
        let wanted = code.model.report.marks
        let rows = Dictionary(code.visibleLines().map { ($0.line + 1, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = wanted.filter { rows[$0.problem.line] != nil }
        while marks.count > shown.count { marks.removeLast().removeFromSuperview() }
        while marks.count < shown.count {
            let view = ProblemMarkView(shown[marks.count])
            view.onPress = { [weak code] in code?.showProblems(at: $0) }
            addSubview(view)
            marks.append(view)
        }
        for (view, mark) in zip(marks, shown) {
            view.set(mark)
            guard let row = rows[mark.problem.line] else { continue }
            let y = convert(NSPoint(x: 0, y: row.top), from: code.textView).y
            let height = CodeLook.lineHeight
            view.frame = NSRect(x: 0, y: y + (row.height - height) / 2, width: bounds.width, height: height)
        }
    }
}
