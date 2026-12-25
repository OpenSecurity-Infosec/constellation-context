import Observation

/// Calls back each time the theme in use changes, until it is let go.
@MainActor
final class WhiteboardThemeWatch {
    private let onChange: @MainActor () -> Void

    init(_ onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        arm()
    }

    private func arm() {
        withObservationTracking { _ = ThemeStore.shared.theme } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.onChange()
                self.arm()
            }
        }
    }
}
