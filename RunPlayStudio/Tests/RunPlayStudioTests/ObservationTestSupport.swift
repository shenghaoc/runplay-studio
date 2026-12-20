import Observation

/// Re-registers an Observation observer for tests that need to observe a
/// sequence of changes from an `@Observable` model. `onChange` runs after the
/// mutation, on the main actor, so it can read the new value.
@MainActor
final class ObservationRecorder {
    private var isCancelled = false
    private var read: (@MainActor () -> Void)?
    private var onChange: (@MainActor () -> Void)?

    func start(
        read: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.read = read
        self.onChange = onChange
        register()
    }

    func cancel() {
        isCancelled = true
        read = nil
        onChange = nil
    }

    private func register() {
        guard !isCancelled, let read else { return }
        withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isCancelled, let onChange = self.onChange else { return }
                onChange()
                self.register()
            }
        }
    }
}
