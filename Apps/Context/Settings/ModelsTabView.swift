import AppKit
import ContextAI
import ContextDomain
import SwiftUI

/// Models, as the canvas draws it: the router, a list of jobs with the model
/// and the thinking each uses, and on the right the chosen job's model,
/// thinking and most tokens. Only the jobs the app really calls are listed;
/// "If it can't answer", "Compare on a real note" and the unbuilt jobs wait
/// for their features (D36).
struct ModelsTabView: View {
    @Bindable var model: SettingsPanelModel
    var aiLoadKey: (() -> String?)?
    var aiStoreKey: ((String) throws -> Void)?
    @State private var showingRouter = false
    @State private var showingModels = false

    /// The jobs called today, in the order the list draws them. A feature adds
    /// its row here when it makes its first call.
    static let jobs: [Job] = [
        Job(
            raw: SettingsContributions.suggestJob, title: "Suggest as I write",
            detail: "For the faded words as you type. When and how much is under Writing.", glyph: .pencil, hasLimit: false),
        Job(raw: "fillIn", title: "Write in a note", detail: "For Fill In My Lines, Summarize, Tidy and Compact", glyph: .document),
        Job(raw: "read", title: "Read a note", detail: "For Extract", glyph: nil),
        Job(raw: "ask", title: "Ask my notes", detail: "For circling part of a board and asking", glyph: .search),
        Job(raw: "stretch", title: "Stretch a paragraph", detail: "For pulling one shorter, or into plainer words", glyph: nil),
        Job(raw: "lens", title: "Look through a lens", detail: "For the client, and what is risky", glyph: nil),
        Job(raw: "goBig", title: "Try on a copy", detail: "For a whole note told another way, on a copy", glyph: nil),
        Job(raw: "style", title: "How I write", detail: "For the weekly look at what you wrote, under Refresh", glyph: nil, hasLimit: false),
    ]

    /// The older name for `jobs`.
    static var liveJobs: [Job] { jobs }

    struct Job: Identifiable, Equatable {
        var raw: String
        var title: String
        var detail: String
        var glyph: SettingsGlyph?
        /// False when how much it may use is set elsewhere: under Writing, or
        /// under Refresh.
        var hasLimit = true
        var id: String { raw }
    }

    /// Models the router is known to offer by name. Anything else can be
    /// typed in the picker.
    static let knownModels: [(name: String, id: String)] = [
        ("Muse Ember 1.1", "muse-ember-1.1"),
        ("Opus 5.6", "claude-opus-5-6"),
        ("Sonnet 5.6", "claude-sonnet-5-6"),
        ("GPT 6.1 Terra", "gpt-6.1-terra"),
    ]

    static func displayName(_ id: String) -> String {
        knownModels.first { $0.id == id }?.name ?? id
    }

    /// The most tokens one run may use: the slider's range and step.
    static let tokenRange: ClosedRange<Int> = 1_000...71_000

    static func tokensText(_ tokens: Int) -> String {
        tokens >= 1000 ? "\(tokens / 1000)k tokens" : "\(tokens) tokens"
    }

    private var chosen: Job { Self.jobs.first { $0.raw == model.selectedJob } ?? Self.jobs[0] }

    var body: some View {
        SettingsColumns(leftExtra: 16) {
            left
        } right: {
            right
        }
        .onAppear {
            if !Self.jobs.contains(where: { $0.raw == model.selectedJob }) { model.selectedJob = Self.jobs[0].raw }
            if model.highlightedID == "aiModel" || model.highlightedID == "aiBaseURL" { showingRouter = true }
        }
        .onChange(of: model.highlightedID) { _, id in
            if id == "aiModel" || id == "aiBaseURL" { showingRouter = true }
        }
    }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "Which model does what").frame(height: 40, alignment: .leading).offset(y: -2)
            Spacer().frame(height: 18)
            routerCard
            if let only = model.modelForEveryJob {
                Text("Every job uses \(Self.displayName(only)), set under Change.")
                    .ctxLine(14, .secondary).lineLimit(1).truncationMode(.middle).padding(.top, 10)
            }
            Spacer().frame(height: 22)
            HStack(spacing: 0) {
                Text("Job").ctxLine(13, .secondary).frame(maxWidth: .infinity, alignment: .leading)
                Text("Model").ctxLine(13, .secondary).frame(width: 140, alignment: .leading)
                Text("Thinking").ctxLine(13, .secondary).frame(width: 80, alignment: .trailing)
            }
            .frame(height: 20)
            .accessibilityHidden(true)
            Spacer().frame(height: 7)
            ForEach(Self.jobs) { job in
                jobRow(job)
                    .padding(.bottom, 6)
            }
            .settingHighlight(model, "models.jobs")
        }
    }

    private var routerCard: some View {
        let host = routerHost
        return HStack(spacing: 0) {
            Circle().fill(Color.ctx(.good)).frame(width: 9, height: 9)
                .padding(.leading, 16).padding(.trailing, 13)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Constellation Router").ctxLine(16).frame(height: 24, alignment: .leading)
                Text(host).ctxLine(14, .secondary).frame(height: 20, alignment: .leading)
            }
            Spacer(minLength: 8)
            Button("Change") { showingRouter = true }
                .buttonStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color.ctx(.accent))
                .padding(.trailing, 16)
                .ctxFocusRing(radius: 6)
                .accessibilityIdentifier("settings.models.change")
                .accessibilityLabel("Change the router")
                .popover(isPresented: $showingRouter, arrowEdge: .bottom) {
                    AISettingsRow(model: model, loadKey: aiLoadKey, storeKey: aiStoreKey)
                        .padding(18)
                        .frame(width: 380)
                }
        }
        .frame(height: 56)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.ctx(.panel)))
        .settingHighlight(model, "aiModel", "aiBaseURL")
        .accessibilityElement(children: .contain)
    }

    private var routerHost: String {
        let base = model.settings.aiBaseURL.flatMap(URL.init(string:)) ?? ModelConfig.standard.baseURL
        return base.host ?? base.absoluteString
    }

    private func jobRow(_ job: Job) -> some View {
        let picked = job.raw == model.selectedJob
        let resolved = model.resolvedJob(job.raw)
        let modelName = resolved.map { Self.displayName($0.model) } ?? ""
        let thinking = resolved.map { $0.thinking.rawValue } ?? ""
        return Button {
            model.selectedJob = job.raw
        } label: {
            HStack(spacing: 0) {
                Group {
                    if let glyph = job.glyph {
                        SettingsGlyphShape(glyph: glyph, color: Color.ctx(picked ? .accent : .secondary))
                    } else {
                        CtxIconShape(icon: .eye, color: Color.ctx(picked ? .accent : .secondary))
                    }
                }
                .padding(.trailing, 12)
                Text(job.title).ctxLine(16).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(modelName).ctxLine(15, .secondary).lineLimit(1).frame(width: 140, alignment: .leading)
                Text(thinking).ctxLine(15, .secondary).frame(width: 80, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.trailing, 2)
            .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(picked ? Color.ctx(.selected) : Color.clear)
            )
            .contentShape(Rectangle())
            .ctxFocusRing(radius: 9)
        }
        .buttonStyle(.plain)
        .padding(.leading, -14)
        .padding(.trailing, -16)
        .accessibilityIdentifier("settings.models.job.\(job.raw)")
        .accessibilityLabel("\(job.title), \(modelName), thinking \(thinking)")
        .accessibilityAddTraits(picked ? [.isSelected] : [])
    }

    // MARK: Right

    private var right: some View {
        let job = chosen
        let resolved = model.resolvedJob(job.raw)
        return VStack(alignment: .leading, spacing: 0) {
            SettingsAsideTitle(title: job.title, line: job.detail)
            Spacer().frame(height: 27)
            SettingsBlockLabel(text: "Model")
            Spacer().frame(height: 7)
            modelField(job, current: resolved?.model ?? "")
            Spacer().frame(height: 26)
            SettingsBlockLabel(text: "Thinking")
            Spacer().frame(height: 7)
            thinkingChoices(job, current: resolved?.thinking ?? .low)
            if job.hasLimit {
                Spacer().frame(height: 26)
                SettingsBlockLabel(text: "Most it may use each time")
                Spacer().frame(height: 14)
                SettingsSlider(
                    model: model, id: SettingsContributions.jobID(job.raw, "maxTokens"), value: Double(resolved?.maxTokens ?? 30_000),
                    range: Double(Self.tokenRange.lowerBound)...Double(Self.tokenRange.upperBound), step: 1_000,
                    label: "Most it may use each time", text: { Self.tokensText(Int($0)) }
                )
                .frame(maxWidth: 440)
                .accessibilityIdentifier("settings.models.maxTokens")
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .id(job.raw)
    }

    private func modelField(_ job: Job, current: String) -> some View {
        Button {
            showingModels = true
        } label: {
            HStack {
                Text(Self.displayName(current)).ctxLine(15).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("Change").ctxLine(14, .accent)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: 440, minHeight: 42, maxHeight: 42)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.ctx(.window)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
            .contentShape(Rectangle())
            .ctxFocusRing(radius: 9)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.models.model")
        .accessibilityLabel("Model for \(job.title)")
        .accessibilityValue(Self.displayName(current))
        .accessibilityHint("Choose another model")
        .popover(isPresented: $showingModels, arrowEdge: .bottom) {
            ModelPicker(current: current) {
                model.setJobModel(job.raw, $0)
                showingModels = false
            }
        }
    }

    private func thinkingChoices(_ job: Job, current: Thinking) -> some View {
        SettingsChoices(
            options: Thinking.allCases, current: current, width: 104,
            title: { $0.rawValue.capitalized }, identifier: { "settings.models.thinking.\($0.rawValue)" }
        ) { model.setJobThinking(job.raw, $0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Thinking for \(job.title)")
    }
}

/// The models to choose from for one job, the job's usual one, and a field
/// for any other name the router knows.
private struct ModelPicker: View {
    let current: String
    /// Nil is the usual one.
    var choose: (String?) -> Void
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ModelsTabView.knownModels, id: \.id) { choice in
                Button { choose(choice.id) } label: {
                    HStack {
                        Text(choice.name).ctxLine(15)
                        Spacer()
                        if choice.id == current { Text("In use").ctxLine(13, .secondary) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.name)
                .accessibilityAddTraits(choice.id == current ? [.isSelected] : [])
            }
            Divider()
            TextField("Another model's name", text: $typed)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let name = typed.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { choose(name) }
                }
                .accessibilityLabel("Another model's name")
            Button("Use the usual one") { choose(nil) }
                .buttonStyle(.ctxOutline)
                .padding(.top, 4)
        }
        .padding(14)
        .frame(width: 280)
    }
}
