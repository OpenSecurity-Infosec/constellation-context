import ContextDomain
import ContextIndex
import ContextVault
import SwiftUI

/// Knowledge, in the look of the Sources board without outside services:
/// the Context vault, and the vaults linked to it (Obsidian, Anytype). Each
/// says whether it answers, how new it is and what AIs may read; on the right
/// is when ⌘K asks the chosen one, and a question to try. Context only reads a
/// linked vault and never adds files to it (ADR-0002).
struct KnowledgeTabView: View {
    var model: SettingsPanelModel
    @State private var noteCount: Int?
    @FocusState private var isTrying: Bool

    static let contextID = SourceCard.contextID

    private var vaults: LinkedVaultsModel { model.linkedVaults }

    private var selection: String {
        get { model.knowledgeSelection }
        nonmutating set { model.knowledgeSelection = newValue }
    }

    var body: some View {
        SettingsColumns(leftExtra: 16) {
            left
        } right: {
            right
        } rightFoot: {
            foot
        }
        .task(id: model.settings.baseVaultPath) { await countNotes() }
        .task { await vaults.followStanding() }
        .onAppear { vaults.opened() }
        .onDisappear { vaults.closed() }
    }

    private var chosenVault: LinkedVault? { vaults.vaults.first { $0.id == selection } }

    private var vaultURL: URL {
        model.settings.baseVaultPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? BaseVault.defaultRoot
    }

    // MARK: Left

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "Where knowledge lives").frame(height: 40, alignment: .leading).offset(y: -2)
            Spacer().frame(height: 18)
            CtxSectionLabel(text: "Kept here").frame(height: 20, alignment: .leading)
            Spacer().frame(height: 2)
            sourceRow(
                id: Self.contextID, name: "Context vault",
                detail: noteCount.map { "\($0.formatted()) note\($0 == 1 ? "" : "s") and files" } ?? "Counting…",
                state: KnowledgeWords.state(vaults.standing), tint: .secondary
            )
            Spacer().frame(height: 24)
            CtxSectionLabel(text: "Asked when needed").frame(height: 20, alignment: .leading)
            Spacer().frame(height: 2)
            if vaults.vaults.isEmpty {
                Text(vaults.listTrouble ?? "Nothing linked. Context can read an Obsidian vault or an Anytype space.")
                    .ctxLine(15, vaults.listTrouble == nil ? .secondary : .warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 12)
            }
            ForEach(vaults.vaults) { vault in
                let health = vaults.health[vault.id], card = vaults.card(vault.id)
                sourceRow(
                    id: vault.id, name: vault.name, detail: KnowledgeWords.detail(vault, card, health),
                    state: KnowledgeWords.state(vault, card, health), tint: .live
                )
                .padding(.bottom, 4)
            }
            Spacer().frame(height: 14)
            addMenu
        }
        .settingHighlight(model, SettingsShown.linkedVaultsID)
    }

    private func sourceRow(id: String, name: String, detail: String, state: KnowledgeWords.State, tint: ThemeToken) -> some View {
        let picked = id == selection
        return Button {
            selection = id
        } label: {
            HStack(spacing: 0) {
                SettingsGlyphShape(glyph: .document, color: Color.ctx(tint)).padding(.trailing, 14)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).ctxLine(16).lineLimit(1).frame(height: 24, alignment: .leading)
                    Text(detail).ctxLine(14, .secondary).lineLimit(1).truncationMode(.tail)
                        .frame(height: 20, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(state.text).ctxLine(13, state.tint).lineLimit(1).fixedSize().padding(.leading, 12)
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
        .help(detail)
        .accessibilityIdentifier("settings.knowledge.\(id)")
        .accessibilityLabel("\(name), \(detail), \(state.text)")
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

    // MARK: Right

    @ViewBuilder private var right: some View {
        VStack(alignment: .leading, spacing: 0) {
            if vaults.step != .idle {
                SettingsAsideTitle(title: "Link an Anytype space", line: "Context reads it as you. Nothing is added to it.")
                Spacer().frame(height: 24)
                LinkedVaultsFlow(model: vaults)
            } else {
                if let vault = chosenVault { linked(vault) } else { contextVault }
                Rectangle().fill(Color.ctx(.line)).frame(height: 1).padding(.top, 22)
                KnowledgeTryView(vaults: vaults, isTyping: $isTrying).padding(.top, 15)
            }
            if let message = vaults.message, vaults.step == .idle {
                Text(message).ctxLine(14, .warn).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
    }

    @ViewBuilder private var contextVault: some View {
        SettingsAsideTitle(title: "Context vault", line: "Your notes, as Markdown files on this Mac.")
        Spacer().frame(height: 27)
        SettingsBlockLabel(text: "Folder")
        Text((vaultURL.path as NSString).abbreviatingWithTildeInPath)
            .ctxLine(15).lineLimit(2).truncationMode(.middle)
            .textSelection(.enabled)
            .padding(.top, 7)
        block("Now", [KnowledgeWords.now(vaults.standing)], "now")
        if let problem = model.hiddenProblem {
            block("AIs may read", ["Nothing for now.", problem], "ais")
        } else {
            block("AIs may read", ["Your notes and files", "Not what is private, or listed at “No AI ever sees”"], "ais")
        }
    }

    @ViewBuilder private func linked(_ vault: LinkedVault) -> some View {
        SettingsAsideTitle(title: vault.name)
        Text("A search copies nothing. Context asks it, as you, and keeps the answer only on screen.")
            .ctxLine(15, .secondary).lineSpacing(4).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
        Spacer().frame(height: 18)
        SettingsTagRow(
            id: "linked.tags", title: "What it knows about", tags: vault.tags ?? [],
            add: { vaults.addTag($0, to: vault.id) }, remove: { vaults.removeTag($0, from: vault.id) })
            // What was typed for one vault is not for the next.
            .id(vault.id)
        if let tags = vault.tags, !tags.isEmpty {
            let isOnly = vault.onlyForTags == true
            SettingsBlockLabel(text: "Ask it when").padding(.top, 24)
            CtxMarkRow(kind: .radio, title: "A search uses one of those tags", chosen: isOnly, markTop: 3) { vaults.setOnlyForTags(vault.id, true) }
                .padding(.top, 7).accessibilityIdentifier("settings.linked.onlyForTags")
            CtxMarkRow(kind: .radio, title: "Any search at all", chosen: !isOnly, markTop: 3) { vaults.setOnlyForTags(vault.id, false) }
                .padding(.top, 9).accessibilityIdentifier("settings.linked.always")
        }
        block("Now", KnowledgeWords.now(vault, vaults.card(vault.id), vaults.health[vault.id]), "now")
        if model.hiddenProblem != nil {
            block("AIs may read", ["Nothing for now.", "Context can’t tell what you keep from AIs. See Settings, AIs."], "ais")
        } else {
            block("AIs may read", ["What you attach to a project, or ask about on its page", "Never a private note, and nothing that ⌘K finds here"], "ais")
        }
    }

    /// A small heading and its lines, the first one brighter.
    private func block(_ title: String, _ lines: [String], _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsBlockLabel(text: title)
            ForEach(Array(lines.enumerated()), id: \.offset) { at, line in
                Text(line).ctxLine(15, at == 0 ? .text : .secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.knowledge.block.\(id)")
    }

    @ViewBuilder private var foot: some View {
        if vaults.step != .idle {
            EmptyView()
        } else if let vault = chosenVault {
            let isPaused = vault.isPaused == true
            HStack(spacing: 10) {
                SettingsButton(title: isPaused ? "Resume" : "Pause", width: 120) { vaults.setPaused(vault.id, !isPaused) }
                    .help(isPaused ? "⌘K asks it again" : "⌘K doesn’t ask it until you resume it. Projects keep what is attached to them.")
                    .accessibilityIdentifier("settings.linked.pause.\(vault.id)")
                    .accessibilityLabel("\(isPaused ? "Resume" : "Pause") \(vault.name)")
                SettingsButton(title: "Disconnect", width: 120) {
                    vaults.unlink(vault)
                    selection = Self.contextID
                }
                .accessibilityIdentifier("settings.linked.unlink.\(vault.id)")
                .accessibilityLabel("Disconnect \(vault.name)")
            }
        } else {
            SettingsButton(title: "Show in Finder", width: 140) {
                NSWorkspace.shared.activateFileViewerSelecting([vaultURL])
            }
            .accessibilityIdentifier("settings.baseVault.reveal")
        }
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
