import ContextDomain
import SwiftUI

/// The Models tab, showing only what works today (D36): the router
/// address with whether it is the default or a saved custom one,
/// the API-key and test rows that already work, and the model for
/// each job that is really called in this build — Fill in and
/// Read behind the AI actions, Ask behind the connection test.
/// One model serves every job today (the meter caps totals, not
/// per-job tokens), so per-job pickers, a per-job cap and Compare
/// are left out rather than shown doing nothing.
struct ModelsTabView: View {
    @Bindable var model: SettingsPanelModel
    var aiLoadKey: (() -> String?)?
    var aiStoreKey: ((String) throws -> Void)?

    /// Jobs really called today: raw `ModelJob` name, displayed
    /// title, and what it is for.
    static let liveJobs: [(raw: String, title: String, detail: String)] = [
        ("fillIn", "Write in a note", "For Summarize, Tidy and Compact"),
        ("read", "Read a note", "For Extract"),
        ("ask", "Ask my notes", "For the connection test above"),
        ("stretch", "Stretch a note", "Make a short note longer"),
        ("lens", "Look through a lens", "Read a note a chosen way"),
        ("drop", "Drop something in", "File a dropped item"),
        ("offer", "Offer a next step", "Suggestions in the background"),
        ("goBig", "Go big", "A larger rewrite"),
        ("onCall", "On call", "Background answers"),
        ("style", "How I write", "Learn my writing style"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            AISettingsRow(model: model, loadKey: aiLoadKey, storeKey: aiStoreKey)

            Text(model.settings.aiBaseURL == nil
                ? "Using the default router address."
                : "Using the custom router address above.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                sectionCaption("Model for each job")
                ForEach(Self.liveJobs, id: \.raw) { job in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(job.title)
                                .font(.system(size: 16))
                            Text(job.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(SettingsPanelModel.effectiveModel(model.settings))
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(job.title), \(SettingsPanelModel.effectiveModel(model.settings)), \(job.detail)")
                }
                Text("One model serves every job today, so there is one Model field above, not one per job.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
    }
}
