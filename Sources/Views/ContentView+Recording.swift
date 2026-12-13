import SwiftUI
import AppKit
import AVFoundation

@MainActor
internal extension ContentView {
    func startRecording() {
        guard !isProcessing else { return }
        guard audioRecorder.hasPermission else {
            permissionManager.requestPermissionWithEducation()
            return
        }
        lastAudioURL = nil
        showSuccess = false
        finalText = nil
        originalFinalText = ""
        editableTranscript = ""
        isEditingTranscript = false
        lastSavedRecordID = nil
        lastCompletedDuration = nil
        lastDictionaryHitCount = 0
        dictionarySuggestion = nil
        dictionarySavedBanner = nil
        dismissStartedAt = nil
        dismissDuration = 0
        remainingDismissDuration = 0
        if !audioRecorder.startRecording() {
            errorMessage = LocalizedStrings.Errors.failedToStartRecording
            showError = true
        }
    }

    func stopAndProcess() {
        guard let audioURL = audioRecorder.stopRecording() else {
            errorMessage = LocalizedStrings.Errors.failedToGetRecordingURL
            showError = true
            return
        }
        NotificationCenter.default.post(name: .recordingStopped, object: nil)
        let duration = audioRecorder.lastRecordingDuration
        // Accidental taps on Right ⌘ (< 0.28 s) or quick modifier chords should dismiss
        // quietly rather than popping up a blocking modal "no audio data" alert.
        if let duration, duration < 0.28 {
            try? FileManager.default.removeItem(at: audioURL)
            streamingPreview.resetDisplay()
            dismissRecorder()
            return
        }
        processAudio(audioURL, duration: duration)
    }

    func transcribeExternalAudioFile(_ audioURL: URL) {
        guard !audioRecorder.isRecording else { return }
        processAudio(audioURL, duration: nil)
    }

    private func processAudio(_ audioURL: URL, duration: TimeInterval?) {
        processingTask?.cancel()
        let requestID = UUID()
        activeTranscriptionID = requestID
        isProcessing = true
        showSuccess = false
        completionTask?.cancel()
        finalText = nil
        originalFinalText = ""
        editableTranscript = ""
        isEditingTranscript = false
        lastSavedRecordID = nil
        lastCompletedDuration = duration
        lastDictionaryHitCount = 0
        dictionarySuggestion = nil
        dictionarySavedBanner = nil
        dismissStartedAt = nil
        dismissDuration = 0
        remainingDismissDuration = 0
        transcriptPasteboardChangeCount = nil
        transcriptWasPasted = false
        transcriptionStartTime = Date()
        progressMessage = "Transcribing..."
        lastAudioURL = audioURL

        processingTask = Task {
            do {
                try Task.checkCancellation()
                // Skip AVURLAsset + AVAudioFile double-open for freshly recorded
                // 16 kHz Float32 WAV files; validate external or legacy files fully.
                if !Float32WAVWriter.isDirectParakeetWAV(url: audioURL) {
                    let validation = await AudioValidator.validateAudioFile(at: audioURL)
                    if case .invalid(let error) = validation { throw error }
                }
                try Task.checkCancellation()
                let rawText = try await parakeetService.transcribe(audioFileURL: audioURL)
                try Task.checkCancellation()
                guard activeTranscriptionID == requestID else { return }

                // If the user held the key in silence without speaking, dismiss quietly
                // without wiping their existing clipboard or saving a blank history entry.
                if rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isProcessing = false
                    transcriptionStartTime = nil
                    streamingPreview.resetDisplay()
                    hideRecordingWindow()
                    return
                }

                let dictResult = CustomDictionaryStore.shared.apply(to: rawText)
                let text = dictResult.text
                lastDictionaryHitCount = dictResult.appliedCount

                guard TranscriptClipboard.copy(text) else {
                    throw NSError(domain: "SpeedyWhisper.Clipboard", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not copy the transcript. Please retry."])
                }
                transcriptPasteboardChangeCount = NSPasteboard.general.changeCount
                if DataManager.shared.isHistoryEnabled {
                    let record = TranscriptionRecord(
                        text: text,
                        provider: .parakeet,
                        duration: duration,
                        modelUsed: parakeetService.selectedModel.rawValue
                    )
                    lastSavedRecordID = record.id
                    await DataManager.shared.saveTranscriptionQuietly(record)
                }
                guard activeTranscriptionID == requestID else { return }
                transcriptionStartTime = nil
                finishTranscription(text: text, requestID: requestID)
            } catch is CancellationError {
                guard activeTranscriptionID == requestID else { return }
                isProcessing = false
                transcriptionStartTime = nil
            } catch {
                guard activeTranscriptionID == requestID else { return }
                isProcessing = false
                transcriptionStartTime = nil
                streamingPreview.resetDisplay()
                hideRecordingWindow()
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    func finishTranscription(text: String, requestID: UUID) {
        isProcessing = false
        soundManager.playCompletionSound()
        // A paste can arrive after copying but before history finishes saving.
        guard !transcriptWasPasted else {
            finalText = nil
            showSuccess = false
            hideRecordingWindow()
            return
        }
        finalText = text
        originalFinalText = text
        editableTranscript = text
        isEditingTranscript = false
        dictionarySuggestion = nil
        dictionarySavedBanner = nil
        // Reset hover latch so a stationary cursor that happened to rest near screen center
        // never traps the Copied confirmation open; moving the mouse > 6 pt pauses it.
        isCardHovered = false
        copiedMouseAnchor = NSEvent.mouseLocation
        showSuccess = true
        updateRecordingWindowSize()
        // A brief confirmation never takes keyboard focus or sends a paste event.
        NSApp.windows.first { $0.title == AppBrand.recordingWindowTitle }?.orderFrontRegardless()
        let fullDuration = TranscriptPresentation.duration(for: text)
        dismissDuration = fullDuration
        remainingDismissDuration = fullDuration
        scheduleAutoDismiss(after: fullDuration, requestID: requestID)
    }

    func scheduleAutoDismiss(after duration: TimeInterval, requestID: UUID?) {
        completionTask?.cancel()
        dismissStartedAt = Date()
        completionTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(duration)) }
            catch { return }
            guard activeTranscriptionID == requestID, !audioRecorder.isRecording, !isProcessing, !isEditingTranscript else { return }
            hideRecordingWindow()
            showSuccess = false
            finalText = nil
            transcriptPasteboardChangeCount = nil
            dismissStartedAt = nil
        }
    }

    func handleHoverChanged(_ hovering: Bool) {
        guard finalText != nil, !isEditingTranscript, !audioRecorder.isRecording, !isProcessing else {
            if !hovering { isCardHovered = false }
            return
        }
        if hovering {
            // Ignore passive hover if the mouse has not moved since Copied appeared.
            if let anchor = copiedMouseAnchor {
                let nowLoc = NSEvent.mouseLocation
                if hypot(nowLoc.x - anchor.x, nowLoc.y - anchor.y) < 6 {
                    return
                }
            }
            guard !isCardHovered else { return }
            isCardHovered = true
            copiedMouseAnchor = nil
            if let started = dismissStartedAt {
                let elapsed = Date().timeIntervalSince(started)
                remainingDismissDuration = max(1.4, remainingDismissDuration - elapsed)
            }
            completionTask?.cancel()
            completionTask = nil
            dismissStartedAt = nil
        } else {
            guard isCardHovered else { return }
            isCardHovered = false
            let resumeTime = max(1.4, remainingDismissDuration)
            remainingDismissDuration = resumeTime
            dismissDuration = max(dismissDuration, resumeTime)
            scheduleAutoDismiss(after: resumeTime, requestID: activeTranscriptionID)
        }
    }

    func beginInlineEdit() {
        guard let current = finalText, !audioRecorder.isRecording, !isProcessing else { return }
        completionTask?.cancel()
        completionTask = nil
        dismissStartedAt = nil
        editableTranscript = current
        isEditingTranscript = true
        dictionarySavedBanner = nil
        refreshDictionarySuggestion()
        updateRecordingWindowSize()
        if let window = NSApp.windows.first(where: { $0.title == AppBrand.recordingWindowTitle }) {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func refreshDictionarySuggestion() {
        guard isEditingTranscript else {
            dictionarySuggestion = nil
            return
        }
        dictionarySuggestion = DictionaryEditDetector.suggest(
            original: originalFinalText,
            edited: editableTranscript,
            existingEntries: CustomDictionaryStore.shared.entries
        )
    }

    func acceptDictionarySuggestion() {
        guard let suggestion = dictionarySuggestion else { return }
        CustomDictionaryStore.shared.addRule(
            heardAs: suggestion.heardAs,
            replaceWith: suggestion.replaceWith
        )
        dictionarySavedBanner = "Added “\(suggestion.replaceWith)” to Dictionary"
        dictionarySuggestion = nil
        lastDictionaryHitCount = max(1, lastDictionaryHitCount)
    }

    func commitInlineEdit() {
        guard isEditingTranscript else { return }
        let updated = editableTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.isEmpty else {
            cancelInlineEdit()
            return
        }
        finalText = updated
        isEditingTranscript = false
        dictionarySuggestion = nil
        if TranscriptClipboard.copy(updated) {
            transcriptPasteboardChangeCount = NSPasteboard.general.changeCount
        }
        if let recordID = lastSavedRecordID {
            Task {
                try? await DataManager.shared.updateTranscriptionText(id: recordID, text: updated)
            }
        }
        updateRecordingWindowSize()
        // Return focus immediately to the user's app so they can hit ⌘V right away,
        // while keeping the compact confirmation visible for a couple seconds.
        NotificationCenter.default.post(name: .restoreFocusToPreviousApp, object: nil)
        let briefDuration: TimeInterval = 2.4
        dismissDuration = briefDuration
        remainingDismissDuration = briefDuration
        if !isCardHovered {
            scheduleAutoDismiss(after: briefDuration, requestID: activeTranscriptionID)
        }
    }

    func cancelInlineEdit() {
        guard isEditingTranscript else { return }
        isEditingTranscript = false
        editableTranscript = finalText ?? ""
        dictionarySuggestion = nil
        dictionarySavedBanner = nil
        updateRecordingWindowSize()
        NotificationCenter.default.post(name: .restoreFocusToPreviousApp, object: nil)
        let briefDuration: TimeInterval = 1.8
        dismissDuration = briefDuration
        remainingDismissDuration = briefDuration
        if !isCardHovered {
            scheduleAutoDismiss(after: briefDuration, requestID: activeTranscriptionID)
        }
    }

    func recopyCurrentTranscript() {
        guard let text = finalText, !text.isEmpty else { return }
        if TranscriptClipboard.copy(text) {
            transcriptPasteboardChangeCount = NSPasteboard.general.changeCount
        }
    }

    func recordingSessionDidStart() {
        completionTask?.cancel()
        completionTask = nil
        finalText = nil
        originalFinalText = ""
        editableTranscript = ""
        isEditingTranscript = false
        lastSavedRecordID = nil
        lastCompletedDuration = nil
        lastDictionaryHitCount = 0
        dictionarySuggestion = nil
        dictionarySavedBanner = nil
        dismissStartedAt = nil
        dismissDuration = 0
        remainingDismissDuration = 0
        transcriptPasteboardChangeCount = nil
        transcriptWasPasted = false
        processingTask?.cancel()
        processingTask = nil
        activeTranscriptionID = nil
        isProcessing = false
        transcriptionStartTime = nil
        showSuccess = false
    }

    func retryLastTranscription() {
        guard !isProcessing, !audioRecorder.isRecording else { return }
        guard let audioURL = lastAudioURL, FileManager.default.fileExists(atPath: audioURL.path) else {
            errorMessage = "No recording is available to retry. Please record again."
            showError = true
            return
        }
        processAudio(audioURL, duration: audioRecorder.lastRecordingDuration)
    }

    func showLastAudioFile() {
        guard let audioURL = lastAudioURL, FileManager.default.fileExists(atPath: audioURL.path) else {
            errorMessage = "The recording is no longer available."
            showError = true
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([audioURL])
    }
}
