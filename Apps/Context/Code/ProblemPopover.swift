import AppKit
import ContextDomain
import SwiftUI

/// What the check found, in a small popover: how many, then each with its
/// line and one sentence. A row takes the person to that place.
struct ProblemPopover: View {
    let report: CodeReport
    let onGo: (CodeReport.Mark) -> Void
    /// Nil when the error has no fix of its own.
    var onFix: (() -> Void)?

    static let width: CGFloat = 340
    static let tallest: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary = report.summary {
                Text(summary)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.ctx(.secondary))
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(report.marks.enumerated()), id: \.offset) { _, mark in
                        Button { onGo(mark) } label: { row(mark) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Self.spoken(mark))
                            .accessibilityHint("Goes to this place in the file")
                    }
                }
            }
            .frame(maxHeight: Self.tallest)
            if let onFix {
                Button("Fix", action: onFix)
                    .buttonStyle(.ctxOutline)
                    .accessibilityHint("Makes the change the problem asks for")
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        .background(Color.ctx(.panel))
        .accessibilityIdentifier("code.problems")
    }

    private func row(_ mark: CodeReport.Mark) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Color.ctx(mark.isError ? .bad : .warn)).frame(width: 7, height: 7)
            Text("Line \(mark.problem.line)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.ctx(.tertiary))
            Text(mark.problem.message)
                .font(.system(size: 13))
                .foregroundStyle(Color.ctx(.text))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    /// What VoiceOver says for one row.
    static func spoken(_ mark: CodeReport.Mark) -> String {
        "\(mark.isError ? "Problem" : "Warning") on line \(mark.problem.line): \(mark.problem.message)"
    }
}
