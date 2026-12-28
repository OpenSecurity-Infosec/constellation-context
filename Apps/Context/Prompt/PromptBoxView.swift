import AppKit
import SwiftUI

/// The prompt box and, above it, the answer. Colors come from the theme, so
/// every theme and paper light work. Faint is the box seen through; solid is
/// the box with the keyboard.
struct PromptBoxView: View {
    @ObservedObject var box: PromptBox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isSolid: Bool { box.phase == .solid }
    private var showsSubject: Bool { isSolid && (!box.subjectLine.isEmpty || box.alongLine != nil) }
    private var isPill: Bool { box.fieldHeight <= PromptTextView.lineHeight + 0.5 && !showsSubject }

    var body: some View {
        VStack(spacing: 8) {
            panel
            boxBody
        }
        .frame(width: box.columnWidth)
        // Room around the box, so a shadow or an edge is never cut by the view.
        .padding(PromptBox.bleed)
        .opacity(box.phase == .hidden ? 0 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: box.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask")
    }

    // MARK: The box

    private var boxBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsSubject { subject }
            HStack(alignment: .top, spacing: 14) {
                PromptFieldView(box: box)
                    .frame(height: box.fieldHeight)
                    .opacity(box.isWorking ? 0.6 : 1)
                trailing.frame(height: PromptTextView.lineHeight)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
        .background { surface }
        .overlay {
            shape
                .strokeBorder(Color.ctx(.faint).opacity(isSolid ? 1 : 0.55), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
        .padding(.horizontal, 1)
        .accessibilityElement(children: .contain)
    }

    /// A pill's ends are plain half circles: at that radius a continuous corner
    /// leaves its border with a stray line beside each end.
    private var shape: RoundedRectangle {
        isPill
            ? RoundedRectangle(cornerRadius: (box.fieldHeight + 26) / 2, style: .circular)
            : RoundedRectangle(cornerRadius: CtxMetrics.popoverRadius, style: .continuous)
    }

    @ViewBuilder
    private var surface: some View {
        if isSolid {
            shape.fill(Color.ctx(.panel)).shadow(color: .black.opacity(0.45), radius: 20, y: 16)
        } else {
            // Seen through. With Reduce Transparency it is a plain surface.
            shape.fill(Color.ctx(.panel).opacity(reduceTransparency ? 1 : 0.5))
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if box.isWorking {
            HStack(spacing: 10) {
                Text(box.workingLine).font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary))
                Button("Stop") { box.stop() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13)).foregroundStyle(Color.ctx(.text))
                    .accessibilityLabel("Stop asking")
                    .accessibilityHint("Escape or Command Period also stop")
                    .accessibilityIdentifier("prompt.stop")
            }
        } else if !box.modelName.isEmpty {
            Text(box.modelName)
                .font(.system(size: 13)).foregroundStyle(Color.ctx(isSolid ? .secondary : .tertiary))
                .lineLimit(1).truncationMode(.middle)
                .accessibilityLabel(box.canSwitchModel ? "Model \(box.modelName). Tab switches model." : "Model \(box.modelName)")
                .accessibilityIdentifier("prompt.model")
        }
    }

    private var subject: some View {
        HStack(spacing: 14) {
            if !box.subjectLine.isEmpty {
                Text(box.subjectLine).accessibilityIdentifier("prompt.subject")
            }
            if let along = box.alongLine {
                HStack(spacing: 4) {
                    if box.alongOn {
                        Text(along)
                        Button { box.alongOn = false } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                .frame(width: 16, height: 16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Leave the project's other notes out")
                        .accessibilityIdentifier("prompt.along.off")
                    } else {
                        Button("Include the project's other notes") { box.alongOn = true }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("prompt.along.on")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("prompt.along")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(Color.ctx(.secondary))
        .lineLimit(1)
    }

    // MARK: The answer

    @ViewBuilder
    private var panel: some View {
        switch box.outcome {
        case .idle, .working:
            EmptyView()
        case .answer(let text, let streaming):
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    Text(Self.readable(text))
                        .font(.system(size: 16, design: .serif))
                        .lineSpacing(6)
                        .foregroundStyle(Color.ctx(.text))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("prompt.answer")
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                if !streaming {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button("Copy") { box.copyAnswer() }
                            .buttonStyle(.ctxOutline).accessibilityIdentifier("prompt.copy")
                        Button("Insert") { box.insertAnswer() }
                            .buttonStyle(.ctxPrimary).accessibilityIdentifier("prompt.insert")
                            .accessibilityHint("Puts the answer in the note at the caret, or below the selection. Command Return does the same")
                    }
                }
            }
            .padding(20)
            .background(panelSurface)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Answer")
        case .held(let line):
            note(line.isEmpty ? "Held in the page." : "Held in the page: \(line)")
        case .failed(let sentence, let needsSettings):
            VStack(alignment: .leading, spacing: 10) {
                Text(sentence)
                    .font(.system(size: 14)).foregroundStyle(Color.ctx(.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("prompt.failed")
                if needsSettings {
                    Button("Open Settings") { box.openSettings() }
                        .buttonStyle(.ctxOutline).accessibilityIdentifier("prompt.settings")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(panelSurface)
            .accessibilityElement(children: .contain)
        }
    }

    private func note(_ line: String) -> some View {
        Text(line)
            .font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(panelSurface)
            .accessibilityIdentifier("prompt.held")
    }

    private var panelSurface: some View {
        RoundedRectangle(cornerRadius: CtxMetrics.popoverRadius, style: .continuous)
            .fill(Color.ctx(.panel).opacity(reduceTransparency ? 1 : 0.95))
            .shadow(color: .black.opacity(0.4), radius: 18, y: 12)
            .overlay(RoundedRectangle(cornerRadius: CtxMetrics.popoverRadius, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
    }

    static func readable(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
