import AppKit
import os.log
import UniformTypeIdentifiers

internal extension AppDelegate {
    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        if !LocalSetupManager.shared.isReady {
            menu.addItem(NSMenuItem(title: "Prepare ScribeKitt...", action: #selector(showLocalSetup), keyEquivalent: ""))
            menu.addItem(NSMenuItem.separator())
        }
        menu.addItem(NSMenuItem(title: LocalizedStrings.Menu.record, action: #selector(toggleRecordWindow), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Transcribe Audio File...", action: #selector(transcribeAudioFile), keyEquivalent: ""))
        menu.addItem(makeSpeechModelMenuItem())
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "History...", action: #selector(showDashboard), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Dictionary...", action: #selector(showDictionary), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Settings...", action: #selector(showSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Setup & Permissions...", action: #selector(showLocalSetup), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: LocalizedStrings.Menu.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        return menu
    }

    private func makeSpeechModelMenuItem() -> NSMenuItem {
        let selected = ParakeetModel.selected()
        let item = NSMenuItem(title: "Speech Model: \(selected.displayName)", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let service = ParakeetService()

        for model in ParakeetModel.allCases {
            let ready = service.isModelCached(for: model)
            let candidate = NSMenuItem(title: model.displayName, action: #selector(selectSpeechModel(_:)), keyEquivalent: "")
            candidate.target = self
            candidate.representedObject = model.rawValue
            candidate.state = model == selected ? .on : .off
            candidate.isEnabled = ready
            candidate.toolTip = ready ? model.detail : "\(model.detail) Model files not found."
            submenu.addItem(candidate)
        }

        item.submenu = submenu
        return item
    }

    @MainActor @objc func selectSpeechModel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let model = ParakeetModel(rawValue: raw) else { return }
        UserDefaults.standard.set(raw, forKey: AppDefaults.Keys.selectedParakeetModel)
        Logger.app.info("Speech model selected: \(model.displayName, privacy: .public)")
        statusItem?.menu = makeStatusMenu()
        // Pre-warm the newly chosen model in the background (also evicts the previous one).
        if ParakeetService().isModelCached(for: model) {
            let repo = model.repoPath
            Task { try? await MLDaemonManager.shared.warmup(type: "parakeet", repo: repo) }
        }
    }

    @MainActor @objc func showDashboard() {
        Logger.app.info("Dashboard menu item selected")
        DashboardWindowManager.shared.showDashboardWindow(selectedNav: .transcripts)
    }

    @MainActor @objc func showDictionary() {
        Logger.app.info("Dictionary menu item selected")
        DashboardWindowManager.shared.showDashboardWindow(selectedNav: .dictionary)
    }

    @MainActor @objc func showSettings() {
        Logger.app.info("Settings menu item selected")
        DashboardWindowManager.shared.showDashboardWindow(selectedNav: .preferences)
    }

    @objc func transcribeAudioFile() {
        guard ensureLocalSetupReady() else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [
            .mpeg4Audio,
            .mp3,
            .wav,
            .aiff,
            .init(filenameExtension: "m4a")!,
            .init(filenameExtension: "aac") ?? .mpeg4Audio,
            .init(filenameExtension: "flac") ?? .audio,
            .init(filenameExtension: "caf") ?? .audio
        ]
        panel.message = "Select an audio file to transcribe"
        panel.prompt = "Transcribe"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.processAudioFile(url)
        }
    }

    private func processAudioFile(_ url: URL) {
        if recordingWindow == nil {
            createRecordingWindow()
        }
        guard let window = recordingWindow else { return }

        if !window.isVisible {
            windowController.toggleRecordWindow(window)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(
                name: .transcribeAudioFile,
                object: url
            )
        }
    }

    @objc func screenConfigurationChanged() {
        AppSetupHelper.resetIconSizeCache()

        if let button = statusItem?.button {
            button.image = AppSetupHelper.createMenuBarIcon()
        }
    }

    @objc func showLocalSetup() {
        LocalSetupWindowController.shared.show { [weak self] in
            guard let self else { return }
            statusItem?.menu = makeStatusMenu()
            toggleRecordWindow()
        }
    }
}
