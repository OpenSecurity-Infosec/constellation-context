import AppKit
import ContextDomain
import SwiftUI

/// The sentence under the line of the first problem, with the one edit that
/// puts it right where there is one. It lies in room the page keeps free, and
/// is no part of the text. When the line goes on below the problem there is no
/// such room, and the foot of the page has the same `Line`.
@MainActor
final class ProblemRow: NSView {
    var onFix: () -> Void = {}
    private var host: NSHostingView<Line>?
    private var shown: (message: String, canFix: Bool, size: CGFloat)?

    func show(_ problem: CodeProblem, canFix: Bool) {
        let size = ContextSettings.shared.fontSize
        toolTip = problem.message
        if let shown, shown == (problem.message, canFix, size) { return }
        shown = (problem.message, canFix, size)
        let line = Line(message: problem.message, fix: canFix ? { [weak self] in self?.onFix() } : nil)
        if let host { return host.rootView = line }
        let host = NSHostingView(rootView: line)
        host.sizingOptions = [.intrinsicContentSize]
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        self.host = host
    }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { host?.fittingSize ?? .zero }
    /// The text's own pointer would say that this can be typed in.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    struct Line: View {
        let message: String
        let fix: (() -> Void)?

        var body: some View {
            HStack(spacing: CodeLook.scaled(22)) {
                Text(message)
                    .font(.system(size: CodeLook.scaled(15)))
                    .foregroundStyle(Color.ctx(.bad))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let fix {
                    Button(action: fix) {
                        Text("Fix")
                            .font(.system(size: CodeLook.scaled(14)))
                            .foregroundStyle(Color.ctx(.text))
                            .frame(width: CodeLook.scaled(56), height: CodeLook.scaled(30))
                            .overlay(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fix this problem")
                    .accessibilityIdentifier("library.code.fix")
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}
