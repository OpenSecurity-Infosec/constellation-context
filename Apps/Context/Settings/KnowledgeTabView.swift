import ContextDomain
import ContextVault
import SwiftUI

/// Knowledge, in the look of the Sources board without outside services:
/// the Context vault, and the vaults linked to it (Obsidian, Anytype), with
/// what Context does with the chosen one on the right. Context only reads a
/// linked vault and never adds files to it (ADR-0002).
struct KnowledgeTabView: View {
    @Bindable var model: SettingsPanelModel
    @State private var vaults: LinkedVaultsModel
    @State private var selection = Self.contextID
    @State private var noteCount: Int?

    static let contextID = "context"

    init(model: SettingsPanelModel, vaults: @autoclosure () -> LinkedVaultsModel = LinkedVaultsModel()) {
        self.model = model
        _vaults = State(initialValue: vaults())
    }

    var body: some View {
        SettingsColumns(leftExtra: 16) {
            left
        } right: {
            right
        } rightFoot: {
            if let vault = chosenVault {
                Button("Disconnect") {
                    vaults.unlink(vault)
                    selection = Self.contextID
                }
                .buttonStyle(.ctxOutline)
                .frame(width: 120)
                .accessibilityIdentifier("settings.linked.unlink.\(vault.id)")
                .accessibilityLabel("Disconnect \(vault.name)")
            } else if selection == Self.contextID {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([vaultURL]) }
                    .buttonStyle(.ctxOutline)
                    .frame(width: 140)
                    .accessibilityIdentifier("settings.baseVault.reveal")
            }
        }
        .task(id: model.settings.baseVaultPath) { await countNotes() }
    }

    private var chosenVault: LinkedVault? { vaults.vaults.first { $0.id == selection } }

    private var vaultURL: URL {
        model.settings.baseVaultPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? BaseVault.defaultRoot
    }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "Where knowledge lives").frame(height: 40, alignment: .leading)
            Spacer().frame(height: 18)
            CtxSectionLabel(text: "Kept here").frame(height: 20, alignment: .leading)
            Spacer().frame(height: 2)
            sourceRow(
                id: Self.contextID, name: "Context vault",
                detail: noteCount.map { "\($0.formatted()) note\($0 == 1 ? "" : "s") and files" } ?? "Counting…",
                glyph: .document, tint: .secondary
            )
            Spacer().frame(height: 24)
            CtxSectionLabel(text: "Kept in sync").frame(height: 20, alignment: .leading)
            Spacer().frame(height: 2)
            if vaults.vaults.isEmpty {
                Text("Nothing linked. Context can read an Obsidian vault or an Anytype space.")
                    .ctxLine(15, .secondary)
                    .padding(.vertical, 12)
            }
            ForEach(vaults.vaults) { vault in
                sourceRow(
                    id: vault.id, name: vault.name,
                    detail: "\(Self.kindName(vault)) · \(vaults.status[vault.id] ?? "")",
                    glyph: .document, tint: .live
                )
                .padding(.bottom, 4)
            }
            Spacer().frame(height: 14)
            addMenu
        }
        .settingHighlight(model, SettingsShown.linkedVaultsID)
    }

    private func sourceRow(id: String, name: String, detail: String, glyph: SettingsGlyph, tint: ThemeToken) -> some View {
        let picked = id == selection
        return Button {
            selection = id
        } label: {
            HStack(spacing: 0) {
                SettingsGlyphShape(glyph: glyph, color: Color.ctx(tint)).padding(.trailing, 14)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).ctxLine(16).lineLimit(1).frame(height: 24, alignment: .leading)
                    Text(detail).ctxLine(14, .secondary).lineLimit(1).truncationMode(.tail)
                        .frame(height: 20, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.trailing, 2)
            .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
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
        .accessibilityIdentifier("settings.knowledge.\(id)")
        .accessibilityLabel("\(name), \(detail)")
        .accessibilityAddTraits(picked ? [.isSelected] : [])
    }

    private var addMenu: some View {
        Menu {
            Button("Link an Obsidian vault…") { vaults.linkObsidian() }
                .accessibilityIdentifier("settings.linked.obsidian")
            Button("Link an Anytype space…") {
                selection = Self.contextID
                vaults.linkAnytype()
            }
            .disabled(vaults.busy)
            .accessibilityIdentifier("settings.linked.anytype")
        } label: {
            Text("+ Add a source").ctxLine(15, .secondary).frame(height: 22)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Add a source")
    }

    static func kindName(_ vault: LinkedVault) -> String { vault.kind == .anytype ? "Anytype" : "Obsidian" }

    // MARK: Right

    @ViewBuilder private var right: some View {
        VStack(alignment: .leading, spacing: 0) {
            if vaults.step != .idle {
                SettingsAsideTitle(title: "Link an Anytype space", line: "Context reads it as you. Nothing is added to it.")
                Spacer().frame(height: 24)
                LinkedVaultsFlow(model: vaults)
            } else if let vault = chosenVault {
                SettingsAsideTitle(title: vault.name, line: Self.kindName(vault))
                Spacer().frame(height: 27)
                SettingsBlockLabel(text: "Now")
                Spacer().frame(height: 7)
                Text(vaults.status[vault.id] ?? "").ctxLine(15).frame(height: 22, alignment: .leading)
                Spacer().frame(height: 26)
                SettingsBlockLabel(text: "Context may")
                Spacer().frame(height: 7)
                Text("Read it and attach it to projects").ctxLine(15).frame(height: 22, alignment: .leading)
                Text("Never add its own files to it").ctxLine(15, .secondary).frame(height: 22, alignment: .leading).padding(.top, 4)
            } else {
                SettingsAsideTitle(title: "Context vault", line: "Your notes, as Markdown files on this Mac.")
                Spacer().frame(height: 27)
                SettingsBlockLabel(text: "Folder")
                Spacer().frame(height: 7)
                Text((vaultURL.path as NSString).abbreviatingWithTildeInPath)
                    .ctxLine(15).lineLimit(2).truncationMode(.middle)
                    .frame(width: 440, alignment: .leading)
                    .textSelection(.enabled)
            }
            if let message = vaults.message, vaults.step == .idle {
                Text(message).ctxLine(14, .warn).padding(.top, 14)
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
    }

    // MARK: Counting

    private func countNotes() async {
        let root = vaultURL
        noteCount = nil
        let count = await Task.detached(priority: .utility) { Self.countFiles(in: root) }.value
        noteCount = count
    }

    /// Notes and files in the vault folder, not counting hidden folders
    /// such as `.context` and `.trash`. Stops counting at a million.
    nonisolated static func countFiles(in root: URL) -> Int {
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return 0 }
        var count = 0
        for case let url as URL in walker {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { count += 1 }
            if count >= 1_000_000 { break }
        }
        return count
    }
}
