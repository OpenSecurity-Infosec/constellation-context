/// Refresh has nothing on a page. `RefreshCenter` runs the jobs, once for the
/// whole app and not for each window, and the tab is in `SettingsContributions`.
enum RefreshFeature: Feature {
    static func install(_ host: FeatureHost) {}
}
