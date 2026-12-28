import AppKit
import ContextDomain
import ContextVault
import SwiftUI

/// General, as the canvas draws it: the page, where it lives and the theme
/// on the left, the Keys on the right. Only settings the app acts on are
/// here (D36): "hide controls", "new notes open in" and "how notes are
/// taken" wait for their features.
struct GeneralTabView: View {
    @Bindable var model: SettingsPanelModel

    var body: some View {
        SettingsColumns {
            left
        } right: {
            keys
        } leftFoot: {
            Text("\(model.chord(.findOrDo).display) finds any setting by name, too.")
                .ctxLine(14, .tertiary)
                .frame(height: 21)
                .padding(.bottom, 13)
        } rightFoot: {
            SettingsButton(title: "Reset all keys", width: 150) {
                model.cancelRecording()
                model.resetAllKeys()
            }
            .accessibilityIdentifier("settings.keys.resetAll")
        }
        .onDisappear { model.cancelRecording() }
    }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "General").frame(height: 40, alignment: .leading).offset(y: -2)
            Spacer().frame(height: 18)
            CtxSectionLabel(text: "The page").frame(height: 20, alignment: .leading)
            Spacer().frame(height: 8)

            row("Vim mode", id: "general.vimMode") {
                CtxToggle(
                    label: "Vim mode",
                    isOn: Binding(get: { model.settings.general.vimMode }, set: { model.setBool("general.vimMode", $0) })
                )
                .accessibilityIdentifier("settings.vimMode")
            }
            gap(14)
            row("Text size", id: "fontSize") {
                Menu {
                    ForEach(11...22, id: \.self) { size in
                        Button("\(size)") { model.setNumber("fontSize", Double(size)) }
                    }
                } label: {
                    Text("\(Int(model.settings.fontSize))").ctxLine(15, .secondary)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("settings.textSize")
                .accessibilityLabel("Text size")
                .accessibilityValue("\(Int(model.settings.fontSize))")
            }
            gap(14)
            row("Theme", id: "general.theme", height: 32) {
                CtxSegmented(
                    options: ColorTheme.allCases,
                    title: { $0.displayName },
                    selection: Binding(
                        get: { model.settings.general.theme },
                        set: { model.setText("general.theme", $0.rawValue) }
                    ),
                    label: "Theme"
                )
                .accessibilityIdentifier("settings.theme")
            }

            gap(26)
            CtxSectionLabel(text: "Where it lives").frame(height: 20, alignment: .leading)
            Spacer().frame(height: 8)

            row("Vault", id: "baseVaultPath") {
                Menu {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([vaultURL]) }
                        .accessibilityIdentifier("settings.baseVault.reveal")
                    Button("Change…") { chooseVault() }
                        .accessibilityIdentifier("settings.baseVault.change")
                } label: {
                    Text((vaultURL.path as NSString).abbreviatingWithTildeInPath)
                        .ctxLine(15, .secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .frame(maxWidth: 300, alignment: .trailing)
                .accessibilityLabel("Vault folder")
                .accessibilityHint("Reveal it in Finder, or choose another folder")
            }
            gap(14)
            VStack(alignment: .leading, spacing: 0) {
                row("Keep a copy of what I copy", id: "clipboardHistory") {
                    CtxToggle(
                        label: "Keep a copy of what I copy",
                        isOn: Binding(
                            get: { model.settings.clipboardHistory },
                            set: { model.setBool("clipboardHistory", $0) }
                        )
                    )
                    .accessibilityIdentifier("settings.clipboardHistory")
                }
                Text("Goes to Clipboard. Passwords are skipped.")
                    .ctxLine(14, .secondary).frame(height: 20, alignment: .leading)
                    .padding(.top, -1)
            }
            gap(15)
            row("Show in the menu bar", id: "showMenuBarExtra") {
                CtxToggle(
                    label: "Show in the menu bar",
                    isOn: Binding(
                        get: { model.settings.showMenuBarExtra },
                        set: { model.setBool("showMenuBarExtra", $0) }
                    )
                )
                .accessibilityIdentifier("settings.showMenuBar")
            }
            if model.settingsFileUnreadable {
                Text("We couldn't read your saved settings, so defaults are in use. The old file is kept beside it.")
                    .ctxLine(13, .secondary)
                    .padding(.top, 20)
            }
        }
    }

    private func gap(_ height: CGFloat) -> some View { Spacer().frame(height: height) }

    /// A 16 point title at the left and its control at the right edge.
    private func row<Trailing: View>(
        _ title: String, id: String, height: CGFloat = 24, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            Text(title).ctxLine(16).lineLimit(1)
            Spacer(minLength: 12)
            trailing()
        }
        .frame(height: height)
        .settingHighlight(model, id)
    }

    private var vaultURL: URL {
        model.settings.baseVaultPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? BaseVault.defaultRoot
    }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose a folder for Context's notes"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.setBaseVault(url)
    }

    // MARK: Right

    private var keys: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsAsideTitle(title: "Keys", line: "Click one to change it.")
            Spacer().frame(height: 29)
            ForEach(KeySlot.groups, id: \.slots) { group in
                if let title = group.title {
                    CtxSectionLabel(text: title).frame(height: 20, alignment: .leading)
                        .padding(.top, 14).padding(.bottom, 8)
                }
                ForEach(group.slots, id: \.self) { slot in
                    HStack(spacing: 12) {
                        Text(slot.title).ctxLine(16).lineLimit(1)
                        Spacer(minLength: 12)
                        keyChip(slot)
                    }
                    .frame(height: 28)
                    .settingHighlight(model, slot.rowID, slot.settingID, "general.keys")
                    .padding(.bottom, 12)
                    if model.keyErrorSlot == slot, let error = model.keyError {
                        Text(error)
                            .ctxLine(14, .warn)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 440, alignment: .leading)
                            .padding(.top, -4).padding(.bottom, 12)
                            .accessibilityIdentifier("settings.keys.error")
                    }
                }
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
    }

    private func keyChip(_ slot: KeySlot) -> some View {
        let recording = model.recordingSlot == slot
        let chord = model.chord(slot)
        return Button {
            toggleRecording(slot)
        } label: {
            SettingsChipLabel(text: recording ? "Press keys" : chord.display, minWidth: 40, emphasized: recording)
                .ctxFocusRing(radius: 7)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.keys.\(slot.rawValue)")
        .accessibilityLabel(slot.title)
        .accessibilityValue(recording ? "Press the new keys" : chord.spoken)
        .accessibilityHint(recording ? "Escape cancels" : "Click, then press the new keys")
    }

    private func toggleRecording(_ slot: KeySlot) {
        model.toggleRecording(slot)
    }
}
