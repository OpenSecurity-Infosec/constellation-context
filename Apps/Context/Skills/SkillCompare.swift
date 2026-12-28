import ContextDomain
import SwiftUI

/// "Show me": the skill here and the copy somebody edited in another app, each
/// difference with both texts and a choice. Nothing is written until the
/// button at the end, and then the same text is in both places.
struct SkillCompare: View {
    @Bindable var model: SkillPageModel
    @State private var choice: SkillChoice

    init(model: SkillPageModel, choice: SkillChoice) {
        self.model = model
        _choice = State(initialValue: choice)
    }

    private var app: String { choice.app.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "\(model.skill), here and in \(app)", size: 24)
            Text(choice.differing.isEmpty
                ? "The text is the same in both. Files that come with it are not."
                : "Choose which text to keep at each place. Both get the same text then.")
                .font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(choice.differing) { part in
                        if case .differ(let id, let here, let there) = part {
                            VStack(alignment: .leading, spacing: 8) {
                                side("Here", here, chosen: !choice.theirs.contains(id), id: "skill.compare.here") { choice.theirs.remove(id) }
                                side("In \(app)", there, chosen: choice.theirs.contains(id), id: "skill.compare.there") { choice.theirs.insert(id) }
                            }
                        }
                    }
                    if !choice.sides.others.isEmpty {
                        Text("Also different: \(choice.sides.others.prefix(8).joined(separator: ", ")). The files from here go over there.")
                            .font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(2)
            }
            .padding(.top, 18)
            if let problem = model.choice?.problem {
                Text(problem).font(.system(size: 14)).foregroundStyle(Color.ctx(.live)).padding(.top, 10)
                    .accessibilityIdentifier("skill.compare.problem")
            }
            Text("Context keeps a copy of what is in \(app) now.")
                .font(.system(size: 13)).foregroundStyle(Color.ctx(.tertiary)).padding(.top, 12)
            HStack(spacing: 10) {
                if choice.differing.count > 1 {
                    Button("All from Here") { choice.theirs = [] }.buttonStyle(.ctxOutline)
                    Button("All from \(app)") { choice.theirs = Set(choice.differing.map(\.id)) }.buttonStyle(.ctxOutline)
                }
                Spacer()
                Button("Cancel") { model.choice = nil }.buttonStyle(.ctxOutline).keyboardShortcut(.cancelAction)
                Button("Use This in Both") { Task { await model.use(choice) } }
                    .buttonStyle(.ctxPrimary).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("skill.compare.use")
            }
            .padding(.top, 14)
        }
        .padding(28)
        .frame(width: 680, height: 560)
        .background(Color.ctx(.window))
    }

    private func side(_ title: String, _ lines: [String], chosen: Bool, id: String, _ choose: @escaping () -> Void) -> some View {
        let words = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        return VStack(alignment: .leading, spacing: 4) {
            CtxMarkRow(kind: .radio, title: title, detail: nil, chosen: chosen, action: choose)
                .accessibilityValue(words)
                .accessibilityIdentifier(id)
            Text(words.isEmpty ? "Nothing here" : words)
                .font(.system(size: 14, design: words.isEmpty ? .default : .monospaced))
                .foregroundStyle(Color.ctx(chosen ? .text : .secondary))
                .textSelection(.enabled)
                .padding(.leading, 28)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.ctx(chosen ? .panel : .window), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.ctx(chosen ? .accent : .line), lineWidth: 1))
    }
}
