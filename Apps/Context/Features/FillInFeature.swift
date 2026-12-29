/// Fill in (board 2): what is missing below the rough lines of a call. The
/// work is in `Apps/Context/FillIn`; this puts it in the Note menu and teaches
/// the prompt box its words.
enum FillInFeature: Feature {
    static let menuID = "fillIn.start"

    static func install(_ host: FeatureHost) {
        host.addNoteMenuItem(FeatureMenuItem(id: menuID, title: "Fill In My Lines") { controller in
            // Never on a note that nobody sees.
            controller.showForPrompt()
            FillIn.start(in: controller.promptInUse)
        })
        host.addPromptCommand(PromptCommand(words: FillIn.words) { FillIn.start(in: $0) })
    }
}
