import ContextDomain
import ContextVault
import SwiftUI

/// The settings window's page: tabs centred in the title row, then the
/// chosen tab's two columns. Search is not drawn at rest: ⌘K, ⌘F or typing
/// opens it in the title row, where the tabs were.
struct SettingsPanelView: View {
    @Bindable var model: SettingsPanelModel
    var aiLoadKey: (() -> String?)?
    var aiStoreKey: ((String) throws -> Void)?
    /// Builds the Usage tab's model when that tab first shows.
    /// Tests inject one backed by a temp meter; the default is only
    /// called on screen, never while other tabs render.
    var makeUsageModel: (@MainActor (SettingsPanelModel) -> UsageTabModel)?
    /// The Knowledge tab's linked vaults. Tests inject a temp registry.
    var makeLinkedVaults: (@MainActor () -> LinkedVaultsModel)?

    @FocusState private var findFocused: Bool

    static let titleRow: CGFloat = 48

    var body: some View {
        // Reading the theme here redraws the page when it changes.
        let _ = model.settings.general.theme
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.titleRow)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            topBar.frame(height: Self.titleRow)
            if model.finding, hasFindAnswer { findResults }
        }
        .background(Color.ctx(.window))
        .ctxWindowBorder()
        // The page runs under the transparent title bar to the top edge.
        .ignoresSafeArea()
        .onChange(of: model.highlightedID) { _, id in
            guard id != nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                if model.highlightedID == id { model.highlightedID = nil }
            }
        }
    }

    // MARK: Title row

    @ViewBuilder private var topBar: some View {
        if model.finding {
            findField
        } else {
            tabs
        }
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(model.visibleTabs, id: \.self) { tab in
                let chosen = model.selectedTab == tab
                Button { model.selectedTab = tab } label: {
                    Text(Self.title(for: tab))
                        .ctxLine(14, chosen ? .text : .secondary)
                        .padding(.horizontal, 16)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(chosen ? Color.ctx(.selected) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .ctxFocusRing(radius: 7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.tab.\(tab.rawValue)")
                .accessibilityLabel("\(Self.title(for: tab)) settings")
                .accessibilityAddTraits(chosen ? [.isSelected] : [])
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 9)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
    }

    private var findField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12))
                .foregroundStyle(Color.ctx(.secondary))
                .accessibilityHidden(true)
            TextField("Find a setting", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color.ctx(.text))
                .focused($findFocused)
                .onSubmit { revealFirst() }
                .onExitCommand { model.endFind() }
                .accessibilityIdentifier("settings.find")
                .accessibilityLabel("Find settings")
            Button { model.endFind() } label: {
                Text("Esc").ctxLine(12, .tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.find.clear")
            .accessibilityLabel("Close find")
        }
        .padding(.horizontal, 12)
        .frame(width: 360, height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ctx(.panel)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
        .frame(maxWidth: .infinity)
        .padding(.top, 9)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { findFocused = true }
    }

    private var hasFindAnswer: Bool { !model.query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var findResults: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.results.isEmpty && !model.matchesLinkedVaultsFind {
                Text("Nothing shown matches that.").ctxLine(14, .secondary).padding(10)
            }
            ForEach(model.results) { info in
                resultRow(id: info.id, title: info.title, tab: info.tab)
            }
            if model.matchesLinkedVaultsFind {
                resultRow(id: SettingsShown.linkedVaultsID, title: SettingsShown.linkedVaultsTitle, tab: .knowledge)
            }
        }
        .padding(6)
        .frame(width: 360)
        .ctxPanel(radius: 10, popover: true)
        .padding(.top, 44)
    }

    private func resultRow(id: String, title: String, tab: SettingTab) -> some View {
        Button { model.reveal(id); model.endFind() } label: {
            HStack {
                Text(title).ctxLine(14)
                Spacer()
                Text(Self.title(for: tab)).ctxLine(13, .secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.find.result.\(id)")
        .accessibilityLabel("\(title), in \(Self.title(for: tab))")
    }

    private func revealFirst() {
        if let first = model.results.first {
            model.reveal(first.id)
            model.endFind()
        } else if model.matchesLinkedVaultsFind {
            model.reveal(SettingsShown.linkedVaultsID)
            model.endFind()
        }
    }

    // MARK: Tabs

    @ViewBuilder private var content: some View {
        switch model.selectedTab {
        case .general:
            GeneralTabView(model: model)
        case .writing:
            WritingTabView(model: model)
        case .models:
            ModelsTabView(model: model, aiLoadKey: aiLoadKey, aiStoreKey: aiStoreKey)
        case .knowledge:
            KnowledgeTabView(model: model, vaults: makeLinkedVaults?() ?? LinkedVaultsModel())
        case .usage:
            // The Usage board is another card's: its single column, under
            // the same title and tabs.
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    CtxPageTitle(text: "Usage").frame(height: 40, alignment: .leading).offset(y: -2)
                    UsageTabView(panel: model, makeModel: makeUsageModel)
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.leading, 64)
                .padding(.top, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .ais:
            AIsTabView(model: model)
        default:
            if let extra = SettingsContributions.tabView(model.selectedTab, model) {
                extra
            } else {
                EmptyView()
            }
        }
    }

    static func title(for tab: SettingTab) -> String {
        switch tab {
        case .general: "General"
        case .writing: "Writing"
        case .models: "Models"
        case .knowledge: "Knowledge"
        case .refresh: "Refresh"
        case .usage: "Usage"
        case .ais: "AIs"
        }
    }
}
