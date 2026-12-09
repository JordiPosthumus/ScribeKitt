import AppKit

internal extension AppDelegate {
    func setupNotificationObservers() {
        NotificationCenter.default.addObserver(self, selector: #selector(onKeyboardAccessChanged),
                                               name: SetupPermissions.keyboardAccessChanged, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(showDashboard),
            name: .welcomeCompleted,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(restoreFocusToPreviousApp),
            name: .restoreFocusToPreviousApp,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onRecordingStopped),
            name: .recordingStopped,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onPressAndHoldSettingsChanged(_:)),
            name: .pressAndHoldSettingsChanged,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onSpeechModelChanged(_:)),
            name: .speechModelChanged,
            object: nil
        )
    }

    @objc private func onSpeechModelChanged(_ notification: Notification) {
        statusItem?.menu = makeStatusMenu()
        let selected = ParakeetModel.selected()
        if ParakeetService().isModelCached(for: selected) {
            let repo = selected.repoPath
            Task { try? await MLDaemonManager.shared.warmup(type: "parakeet", repo: repo) }
        }
    }

    @objc private func onKeyboardAccessChanged() {
        // Reinstall monitors after permission is granted, without interrupting a hold.
        guard !isHoldRecordingActive else { return }
        configureShortcutMonitors()
    }

    @objc private func onPressAndHoldSettingsChanged(_ notification: Notification) {
        configureShortcutMonitors()
    }
}
