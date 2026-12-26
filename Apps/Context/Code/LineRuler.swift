import AppKit
import ContextDomain

/// One mark in the ruler: a dot on the line of a problem. A button for the
/// mouse and for VoiceOver; the keyboard has F8 and the context menu.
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
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(mark.isError ? .bad : .warn).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()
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

/// Line numbers beside the text, and a dot on a line with a problem. The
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
        ruleThickness = Self.thickness(lines: 1)
        setAccessibilityElement(false)
    }

    required init(coder: NSCoder) { fatalError("not from a nib") }

    private static func font() -> NSFont {
        .monospacedDigitSystemFont(ofSize: max(10, ContextTheme.monoFont.pointSize * 0.8), weight: .regular)
    }

    /// Wide enough for the biggest number, with room for the dot.
    static func thickness(lines: Int) -> CGFloat {
        let digits = max(3, String(lines).count)
        let width = ("0" as NSString).size(withAttributes: [.font: font()]).width
        return (CGFloat(digits) * width + 32).rounded(.up)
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
        let caretLine = code.caretLine
        let error = code.model.report.error?.line, warnings = Set(code.model.report.marks.filter { !$0.isError }.map(\.problem.line))
        for row in code.visibleLines() {
            let number = row.line + 1
            let token: ThemeToken = number == error ? .bad : warnings.contains(number) ? .warn : row.line == caretLine ? .text : .tertiary
            let text = NSAttributedString(string: String(number), attributes: [.font: font, .foregroundColor: ContextTheme.color(token)])
            let size = text.size()
            let y = convert(NSPoint(x: 0, y: row.top), from: code.textView).y + (row.height - size.height) / 2
            text.draw(at: NSPoint(x: bounds.width - 10 - size.width, y: y))
        }
        ContextTheme.color(.lineSoft).setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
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
            view.frame = NSRect(x: 5, y: y + (row.height - 12) / 2, width: 12, height: 12)
        }
    }
}
