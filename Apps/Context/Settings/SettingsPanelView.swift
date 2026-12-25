import ContextDomain
import ContextVault
import SwiftUI

/// The settings panel: a tab bar, rows and a find field, driven by
/// `SettingsRegistry` and filtered to `SettingsShown`.
struct SettingsPanelView: View {
    @Bindable var model: SettingsPanelModel
    var aiLoadKey: (() -> String?)?
    var aiStoreKey: ((String) throws -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabBar
            findField
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(Self.title(for: model.selectedTab))
                        .font(.system(size: 30, design: .serif))
                        .accessibilityAddTraits(.isHeader)
                    content
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.ctxEditorBackground)
        .background {
            // Keyboard-only undo/redo; no visible chrome.
            ZStack {
                Button("Undo") { model.undo() }
                    .disabled(!model.canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                    .accessibilityIdentifier("settings.undo")
                    .accessibilityLabel("Undo last setting change")
                Button("Redo") { model.redo() }
                    .disabled(!model.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .accessibilityIdentifier("settings.redo")
                    .accessibilityLabel("Redo setting change")
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(false)
        }
        .onChange(of: model.highlightedID) { _, id in
            guard id != nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                if model.highlightedID == id { model.highlightedID = nil }
            }
        }
    }

    // MARK: - Tab bar and find

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(model.visibleTabs, id: \.self) { tab in
                Button(Self.title(for: tab)) { model.selectedTab = tab }
                    .buttonStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(model.selectedTab == tab ? Color.primary : Color.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(model.selectedTab == tab ? Color.primary.opacity(0.12) : Color.clear)
                    )
                    .accessibilityIdentifier("settings.tab.\(tab.rawValue)")
                    .accessibilityLabel("\(Self.title(for: tab)) settings")
                    .accessibilityAddTraits(model.selectedTab == tab ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 14)
    }

    private var findField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Find settings", text: $model.query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("settings.find")
                    .accessibilityLabel("Find settings")
                if !model.query.isEmpty {
                    Button("Clear") { model.query = "" }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.find.clear")
                        .accessibilityLabel("Clear find")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                if model.results.isEmpty && !model.matchesLinkedVaultsFind {
                    Text("Nothing shown matches that.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.results) { info in
                        Button { model.reveal(info.id) } label: {
                            HStack {
                                Text(info.title)
                                Spacer()
                                Text(Self.title(for: info.tab))
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.find.result.\(info.id)")
                        .accessibilityLabel("\(info.title), in \(Self.title(for: info.tab))")
                    }
                    if model.matchesLinkedVaultsFind {
                        Button { model.reveal(SettingsShown.linkedVaultsID) } label: {
                            HStack {
                                Text(SettingsShown.linkedVaultsTitle)
                                Spacer()
                                Text(Self.title(for: .knowledge))
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.find.result.\(SettingsShown.linkedVaultsID)")
                        .accessibilityLabel("\(SettingsShown.linkedVaultsTitle), in \(Self.title(for: .knowledge))")
                    }
                }
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Tabs

    @ViewBuilder
    private var content: some View {
        switch model.selectedTab {
        case .general:
            generalTab
        case .models:
            VStack(alignment: .leading, spacing: 12) {
                sectionCaption("Models")
                AISettingsRow(model: model, loadKey: aiLoadKey, storeKey: aiStoreKey)
            }
        case .knowledge:
            VStack(alignment: .leading, spacing: 12) {
                sectionCaption("Outside sources")
                highlighted(SettingsShown.linkedVaultsID) {
                    LinkedVaultsSection()
                }
            }
        default:
            EmptyView()
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.settingsFileUnreadable {
                Text("We couldn't read your saved settings, so defaults are in use. The old file is kept beside it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                sectionCaption("The page")
                highlighted("fontSize") {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Text size")
                            Spacer()
                            Text("\(Int(model.settings.fontSize)) pt")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { Double(model.settings.fontSize) },
                                set: { model.updateSlider("fontSize", $0) }
                            ),
                            in: 11...22, step: 1,
                            onEditingChanged: { editing in
                                if editing { model.beginSlider("fontSize") } else { model.endSlider("fontSize") }
                            }
                        )
                        .accessibilityIdentifier("settings.textSize")
                        .accessibilityLabel("Text size in points")
                    }
                }
                highlighted("pinOnTop") {
                    Toggle("Keep the window on top", isOn: Binding(
                        get: { model.settings.pinOnTop },
                        set: { model.setBool("pinOnTop", $0) }
                    ))
                    .accessibilityIdentifier("settings.pinOnTop")
                    .accessibilityLabel("Keep the window on top")
                }
                highlighted("showMenuBarExtra") {
                    Toggle("Show in the menu bar", isOn: Binding(
                        get: { model.settings.showMenuBarExtra },
                        set: { model.setBool("showMenuBarExtra", $0) }
                    ))
                    .accessibilityIdentifier("settings.showMenuBar")
                    .accessibilityLabel("Show in the menu bar")
                }
                highlighted("showInDock") {
                    Toggle("Show in the Dock", isOn: Binding(
                        get: { model.settings.showInDock },
                        set: { model.setBool("showInDock", $0) }
                    ))
                    .accessibilityIdentifier("settings.showInDock")
                    .accessibilityLabel("Show in the Dock")
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                sectionCaption("Where it lives")
                highlighted("baseVaultPath") {
                    baseVaultRow
                }
                highlighted("clipboardHistory") {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Keep a copy of what I copy", isOn: Binding(
                            get: { model.settings.clipboardHistory },
                            set: { model.setBool("clipboardHistory", $0) }
                        ))
                        .accessibilityIdentifier("settings.clipboardHistory")
                        .accessibilityLabel("Keep a copy of what I copy")
                        Text("Copies become editable notes in the Clipboard pad. Password-manager copies are skipped; untouched entries leave after 30 days.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Toggle with ⌥A from anywhere. Notes are Markdown files in your base vault, on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var baseVaultRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Vault")
                Spacer()
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([vaultURL])
                }
                .accessibilityIdentifier("settings.baseVault.reveal")
                .accessibilityLabel("Reveal vault folder")
                Button("Change…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.message = "Choose a folder for Context's notes"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    model.setBaseVault(url)
                }
                .accessibilityIdentifier("settings.baseVault.change")
                .accessibilityLabel("Change vault folder")
            }
            Text(vaultURL.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var vaultURL: URL {
        model.settings.baseVaultPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? BaseVault.defaultRoot
    }

    // MARK: - Rows

    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
    }

    private func highlighted<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, model.highlightedID == id ? 8 : 0)
            .padding(.vertical, model.highlightedID == id ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.ctxAccent.opacity(model.highlightedID == id ? 0.18 : 0))
            )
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
