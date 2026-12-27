import ContextAI
import ContextDomain
import SwiftUI

/// Writing, as the canvas draws it: whether and when the writer suggests, how
/// much, and which models on the left; what it is told, what it learns from
/// and how it did on the right. Each row is one the writer follows today.
struct WritingTabView: View {
    @Bindable var model: SettingsPanelModel
    @FocusState private var tellFocused: Bool
    /// Why "Try it on a page" could not.
    @State private var tryProblem: String?

    private var writing: WritingSettings { model.settings.writing }

    var body: some View {
        SettingsColumns(leftExtra: 16) {
            left
        } right: {
            right
        } rightFoot: {
            tryIt
        }
        .onDisappear { model.commitInstructions() }
    }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "Writing with you").frame(height: 40, alignment: .leading).offset(y: -2)
            gap(12)
            HStack {
                Text("Suggest as I write").ctxLine(16)
                Spacer(minLength: 12)
                CtxToggle(label: "Suggest as I write", isOn: Binding(get: { writing.on }, set: { model.setBool("writing.on", $0) }))
                    .accessibilityIdentifier("settings.writing.on")
            }
            .frame(height: 24)
            .settingHighlight(model, "writing.on")
            gap(16)
            VStack(alignment: .leading, spacing: 0) {
                when
                gap(20)
                howMuch
                gap(22)
                models
            }
            .disabled(!writing.on)
            .opacity(writing.on ? 1 : 0.45)
        }
    }

    private var when: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxSectionLabel(text: "When").frame(height: 20, alignment: .leading)
            gap(6)
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    check("At the end of a sentence", "writing.atSentenceEnd", writing.atSentenceEnd)
                    check("When I stop partway through one", "writing.midSentence", writing.midSentence)
                    check("On an empty line", "writing.onEmptyLine", writing.onEmptyLine)
                }
                .disabled(writing.onlyWhenAsked)
                .opacity(writing.onlyWhenAsked ? 0.45 : 1)
                check("Only when I press \(model.chord(.suggestNow).display)", "writing.onlyWhenAsked", writing.onlyWhenAsked)
            }
            gap(20)
            HStack(spacing: 0) {
                Text("Wait this long first").ctxLine(15).lineLimit(1).frame(width: 186, alignment: .leading)
                SettingsSlider(
                    model: model, id: "writing.waitMS", value: Double(writing.waitMS), range: 0...2_000, step: 100,
                    label: "Wait this long first", width: 250, text: { "\(($0 / 1_000).formatted(.number.precision(.fractionLength(1)))) s" }
                )
                .accessibilityIdentifier("settings.writing.waitMS")
            }
            .frame(height: 24)
            .settingHighlight(model, "writing.waitMS")
            gap(14)
            // A narrow window drops "until the next paragraph", never the name.
            ViewThatFits(in: .horizontal) {
                quietRow(Self.quietText(writing.quietAfterPasses))
                quietRow(Self.quietText(writing.quietAfterPasses, short: true))
            }
            .frame(height: 24)
            .settingHighlight(model, "writing.quietAfterPasses")
        }
    }

    private func quietRow(_ value: String) -> some View {
        HStack {
            Text("Go quiet after I pass on").ctxLine(15).lineLimit(1)
            Spacer(minLength: 12)
            Menu {
                ForEach([2, 3, 4, 6, 10], id: \.self) { count in
                    Button(Self.quietText(count)) { model.setNumber("writing.quietAfterPasses", Double(count)) }
                }
                Button(Self.quietText(0)) { model.setNumber("writing.quietAfterPasses", 0) }
            } label: {
                Text(value).ctxLine(15, .secondary)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityIdentifier("settings.writing.quietAfterPasses")
            .accessibilityLabel("Go quiet after I pass on")
            .accessibilityValue(Self.quietText(writing.quietAfterPasses))
        }
    }

    static func quietText(_ passes: Int, short: Bool = false) -> String {
        let until = short ? "" : ", until the next paragraph"
        return switch passes {
        case ...0: "never"
        case 1: "1\(until)"
        default: "\(passes) in a row\(until)"
        }
    }

    private func check(_ title: String, _ id: String, _ on: Bool) -> some View {
        CtxMarkRow(kind: .checkbox, title: title, detail: nil, chosen: on) { model.setBool(id, !on) }
            .frame(height: 24)
            .accessibilityIdentifier("settings.\(id)")
            .settingHighlight(model, id)
    }

    private var howMuch: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxSectionLabel(text: "How much").frame(height: 20, alignment: .leading)
            gap(6)
            SettingsChoices(
                options: SuggestLength.allCases, current: writing.length, width: 178,
                title: {
                    switch $0 {
                    case .words: "A few words"
                    case .sentence: "The sentence"
                    case .paragraph: "The paragraph"
                    }
                },
                identifier: { "settings.writing.length.\($0.rawValue)" }
            ) { model.setText("writing.length", $0.rawValue) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("How much")
        }
        .settingHighlight(model, "writing.length")
    }

    // MARK: Models

    @ViewBuilder private var models: some View {
        let next = model.chord(.nextModel).display
        VStack(alignment: .leading, spacing: 0) {
            CtxSectionLabel(text: "Models, in \(next) order").frame(height: 20, alignment: .leading)
            gap(8)
            if let only = model.modelForEveryJob {
                Text(ModelsTabView.displayName(only)).ctxLine(15).lineLimit(1).truncationMode(.middle).frame(height: 24)
                Text("One model is set for every job, under Change on the Models tab.")
                    .ctxLine(14, .secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                    .settingHighlight(model, "writing.askOthers", "writing.models")
            } else {
                modelRows.settingHighlight(model, "writing.models")
                if model.writerModels.count > 1 { askOthers(next).settingHighlight(model, "writing.askOthers") }
            }
        }
    }

    private var modelRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            let names = model.writerModels
            ForEach(Array(names.enumerated()), id: \.element) { place, name in
                HStack(spacing: 0) {
                    Text("\(place + 1)").ctxLine(15, .secondary).frame(width: 28, alignment: .leading).accessibilityHidden(true)
                    Menu {
                        ForEach(ModelsTabView.knownModels, id: \.id) { choice in
                            Button(choice.name) { model.setWriterModel(at: place, choice.id) }
                        }
                        if names.count > 1 {
                            Divider()
                            Button("Remove") { model.removeWriterModel(at: place) }
                        }
                    } label: {
                        Text(ModelsTabView.displayName(name)).ctxLine(15).lineLimit(1).truncationMode(.middle)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .accessibilityIdentifier("settings.writing.model.\(place + 1)")
                    .accessibilityLabel("Model \(place + 1)")
                    .accessibilityValue(ModelsTabView.displayName(name))
                    Spacer(minLength: 12)
                    // Only the first is sent a thinking level, so the others
                    // answer without one: instant.
                    if let thinking = place == 0 ? model.resolvedJob(SettingsContributions.suggestJob)?.thinking : .instant {
                        Text(thinking.rawValue).ctxLine(15, .secondary)
                    }
                }
                .frame(height: 24)
            }
            let more = ModelsTabView.knownModels.filter { !names.contains($0.id) }
            if names.count < 3, !more.isEmpty {
                Menu {
                    ForEach(more, id: \.id) { choice in Button(choice.name) { model.addWriterModel(choice.id) } }
                } label: {
                    Text("+ Add a model").ctxLine(15, .secondary)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("settings.writing.model.add")
                .accessibilityLabel("Add a model")
            }
        }
    }

    private func askOthers(_ next: String) -> some View {
        let count = model.writerModels.count, all = count == 2 ? "both" : count == 3 ? "all three" : "all of them"
        return VStack(alignment: .leading, spacing: 0) {
            gap(19)
            HStack(spacing: 12) {
                Text(count == 2 ? "Ask the second" : count == 3 ? "Ask 2 and 3" : "Ask the others").ctxLine(15).lineLimit(1)
                Spacer(minLength: 12)
                SettingsChoices(
                    options: AskOthers.allCases, current: writing.askOthers, width: 138,
                    title: { $0 == .whenPressed ? "when I press \(next)" : "every time" },
                    identifier: { "settings.writing.askOthers.\($0.rawValue)" }
                ) { model.setText("writing.askOthers", $0.rawValue) }
                .frame(width: 282)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Ask the other models")
            }
            Text("Asking \(all) every time \(writing.askOthers == .whenPressed ? "would use" : "uses") about \(count) times the tokens.")
                .ctxLine(14, .secondary).frame(minHeight: 21, alignment: .leading).padding(.top, 7)
        }
    }

    private func gap(_ height: CGFloat) -> some View { Spacer().frame(height: height) }

    // MARK: Right

    private var right: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                SettingsAsideTitle(title: "What it’s told")
                gap(10)
                tell
                gap(24)
                roomForPages
                gap(23)
                WriterTagRow(model: model, id: "writing.learnFrom", title: "Learn how I write from")
                gap(20)
                WriterTagRow(model: model, id: "writing.neverFrom", title: "Never from", fixed: ["#private"], fixedWords: ["what an AI wrote"])
            }
            .disabled(!writing.on)
            .opacity(writing.on ? 1 : 0.45)
            gap(24)
            Rectangle().fill(Color.ctx(.line)).frame(height: 1)
            gap(15)
            WriterRecordView(model: model)
        }
        .frame(maxWidth: 440, alignment: .leading)
    }

    private var roomForPages: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsBlockLabel(text: "Room for your own writing")
            SettingsSlider(
                model: model, id: "writing.roomTokens", value: Double(WriterSettingsMap.rules(from: writing).roomTokens),
                range: Double(WriterSettingsMap.roomTokens.lowerBound)...Double(WriterSettingsMap.roomTokens.upperBound), step: 500,
                label: "Room for your own writing", text: { "\(WriterFromView.short(Int($0))) tokens" }
            )
            .accessibilityIdentifier("settings.writing.roomTokens")
            .padding(.top, 10)
            Text("More room sounds more like you, and answers slower.").ctxLine(14, .secondary).frame(height: 21, alignment: .leading).padding(.top, 7)
        }
        .settingHighlight(model, "writing.roomTokens")
    }

    @ViewBuilder private var tryIt: some View {
        if let run = model.writing.tryIt {
            VStack(alignment: .leading, spacing: 6) {
                if let tryProblem { Text(tryProblem).ctxLine(14, .live).fixedSize(horizontal: false, vertical: true) }
                SettingsButton(title: "Try it on a page", width: 190) {
                    model.commitInstructions()
                    tryProblem = run()
                }
                .accessibilityIdentifier("settings.writing.tryIt")
                .disabled(!writing.on)
                .opacity(writing.on ? 1 : 0.45)
            }
        }
    }

    private var tell: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.instructionsDraft != nil {
                TextEditor(text: Binding(get: { model.instructionsDraft ?? "" }, set: { if model.instructionsDraft != nil { model.instructionsDraft = $0 } }))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.text))
                    .scrollContentBackground(.hidden)
                    .focused($tellFocused)
                    // The editor keeps 5 points at each side for itself.
                    .padding(.horizontal, -5)
                    .accessibilityIdentifier("settings.writing.instructions.field")
                    .accessibilityLabel("What it’s told")
                    .onAppear { tellFocused = true }
            } else {
                ScrollView {
                    Text(WriterSettingsMap.told(writing) ?? SuggestParts.original)
                        .ctxLine(14)
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            HStack {
                if model.instructionsDraft != nil {
                    link("Done", .accent, id: "done") { model.commitInstructions() }
                } else {
                    link("Edit", .accent, id: "edit") { model.instructionsDraft = WriterSettingsMap.told(writing) ?? SuggestParts.original }
                    Spacer()
                    if WriterSettingsMap.told(writing) != nil {
                        link("Put back the original", .secondary, id: "original") { model.setText("writing.instructions", nil) }
                    }
                }
            }
            .frame(height: 22)
            .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 440, minHeight: 172, maxHeight: 172, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
        .settingHighlight(model, "writing.instructions")
    }

    private func link(_ title: String, _ token: ThemeToken, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).ctxLine(14, token) }
            .buttonStyle(.plain)
            .ctxFocusRing(radius: 4)
            .accessibilityIdentifier("settings.writing.instructions.\(id)")
    }
}
