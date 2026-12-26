/// Code files open in the editor in code mode: colors, line numbers, problem
/// marks, Format. The pane is made by the Library's maker table.
enum CodeFeature: Feature {
    @MainActor static func install(_ host: FeatureHost) { CodeFilePane.install() }
}
