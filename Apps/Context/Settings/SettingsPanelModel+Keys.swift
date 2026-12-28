import ContextAI
import ContextDomain
import Foundation

/// The Keys column, the find field and the per-job model rows: the parts of
/// the panel model the canvas pages added. Every change goes through the
/// store and the relayers like the rest, and is one undo step.
extension SettingsPanelModel {
    // MARK: Keys

    var keyState: KeyState { KeyState(settings) }

    func chord(_ slot: KeySlot) -> KeyChord { keyState.chord(slot) }

    var keysAreDefault: Bool { keyState.isDefault }

    /// Saves `chord` for `slot` when it is allowed. A refused key changes
    /// nothing and leaves one plain sentence in `keyError`.
    @discardableResult
    func setKey(_ slot: KeySlot, _ chord: KeyChord) -> Bool {
        let before = KeyState(store.get())
        guard chord != before.chord(slot) else {
            keyError = nil
            return true
        }
        if let refusal = KeyBindings.refusal(for: chord, slot: slot, state: before, menu: menuKeysProvider()) {
            keyError = refusal
            keyErrorSlot = slot
            return false
        }
        keyError = nil
        var after = before
        after.set(chord, for: slot)
        changeKeys(to: after, actionName: slot.title)
        return true
    }

    /// Starts listening for a new key for `slot`, or stops when it is
    /// already listening for it.
    func toggleRecording(_ slot: KeySlot) {
        if recordingSlot == slot {
            cancelRecording()
            return
        }
        keyError = nil
        recordingSlot = slot
        keyRecorder.start { [weak self] chord in
            guard let self else { return }
            self.recordingSlot = nil
            if let chord { self.setKey(slot, chord) }
        }
    }

    /// Stops listening and switches the global hotkey back on. Safe to
    /// call when nothing is recording. The window calls it on close and
    /// when it stops being the key window.
    func cancelRecording() {
        guard recordingSlot != nil || keyRecorder.isRecording else { return }
        keyRecorder.stop()
        recordingSlot = nil
    }

    /// Every key back as shipped, as one undo step.
    func resetAllKeys() {
        keyError = nil
        var after = KeyState(store.get())
        after.resetAll()
        changeKeys(to: after, actionName: "Reset all keys")
    }

    private func changeKeys(to after: KeyState, actionName: String) {
        let before = KeyState(store.get())
        guard after != before else { return }
        store.update { after.write(to: &$0) }
        settings = store.get()
        store.write()
        relayers.keysChanged()
        relayers.writerChanged()
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.changeKeys(to: before, actionName: actionName) }
        }
        undoManager.setActionName(actionName)
    }

    // MARK: Find

    /// Draws the find field. Typing seeds it.
    func beginFind(seed: String = "") {
        finding = true
        query += seed
    }

    func endFind() {
        finding = false
        query = ""
    }

    // MARK: Models

    /// What a job really uses now: the person's choice, or the job's own.
    func resolvedJob(_ job: String) -> ResolvedModel? {
        var resolved = settings.models.resolved(job)
        if job == SettingsContributions.suggestJob, let first = writerModels.first { resolved?.model = first }
        return resolved
    }

    func setJobModel(_ job: String, _ model: String?) {
        if job == SettingsContributions.suggestJob {
            setWriterModel(at: 0, model ?? WritingSettings().models[0])
        } else {
            setText(SettingsContributions.jobID(job, "model"), model)
        }
    }

    // MARK: Writing

    /// The writer's models in ⌃⇥ order, as it asks them.
    var writerModels: [String] { WriterSettingsMap.models(settings.writing, pinned: nil) }

    /// One model typed for every job (under Change on the Models tab).
    var modelForEveryJob: String? { settings.aiModel.flatMap { $0.isEmpty ? nil : $0 } }

    /// Puts a model at one place in the order. One that is listed already
    /// changes places with it, so none is listed twice.
    func setWriterModel(at place: Int, _ model: String) {
        var models = writerModels
        guard models.indices.contains(place) else { return }
        if let other = models.firstIndex(of: model) { models.swapAt(place, other) } else { models[place] = model }
        setText("writing.models", models.joined(separator: "\n"))
    }

    func addWriterModel(_ model: String) {
        guard !writerModels.contains(model) else { return }
        setText("writing.models", (writerModels + [model]).joined(separator: "\n"))
    }

    /// The last one stays: the writer needs somebody to ask.
    func removeWriterModel(at place: Int) {
        var models = writerModels
        guard models.count > 1, models.indices.contains(place) else { return }
        models.remove(at: place)
        setText("writing.models", models.joined(separator: "\n"))
    }

    /// Saves what was typed into "What it's told", in place of the original.
    /// Nothing typed, or the original unchanged, is the original.
    func commitInstructions() {
        guard let draft = instructionsDraft else { return }
        instructionsDraft = nil
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        setText("writing.instructions", text.isEmpty || text == SuggestParts.original ? nil : text)
    }

    func setJobThinking(_ job: String, _ thinking: Thinking) {
        setText(SettingsContributions.jobID(job, "thinking"), thinking.rawValue)
    }

    func setJobMaxTokens(_ job: String, _ tokens: Int) {
        setNumber(SettingsContributions.jobID(job, "maxTokens"), Double(tokens))
    }
}
