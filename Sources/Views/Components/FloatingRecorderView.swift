import SwiftUI

/// Retrofuturistic KITT-inspired floating dictation HUD with live spectral voice wave,
/// provisional live transcript, self-dismissing clipboard confirmation, and inline quick-edit.
internal struct FloatingRecorderView: View {
    let status: AppStatus
    let audioLevel: Float
    let recordingStartedAt: Date?
    var waveformSamples: [Float] = []
    var meterState: AudioMeterState? = nil
    var modelDisplayName: String = ParakeetModel.v2English.displayName
    var lastDuration: TimeInterval? = nil
    var dictionaryHitCount: Int = 0
    var stableText = ""
    var draftText = ""
    var streaming = false
    var preparingPreview = false
    var previewProblem: String?
    var finalText: String?
    var isEditing = false
    var editableText: Binding<String>? = nil
    var dictionarySuggestion: DictionarySuggestion? = nil
    var dictionarySavedBanner: String? = nil
    var dismissStartedAt: Date? = nil
    var dismissTotalDuration: TimeInterval = 0
    var dismissRemainingDuration: TimeInterval = 0
    var isHovered = false
    var availableSize = TranscriptPresentation.defaultAvailableSize
    let onPrimaryAction: () -> Void
    let onDismiss: () -> Void
    var onBeginEdit: (() -> Void)? = nil
    var onCommitEdit: (() -> Void)? = nil
    var onCancelEdit: (() -> Void)? = nil
    var onAcceptDictionarySuggestion: (() -> Void)? = nil
    var onRecopy: (() -> Void)? = nil
    var onHoverChanged: ((Bool) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var editorFocused: Bool
    @State private var completionGlow = false
    @State private var copiedFeedback = false
    @State private var cachedLayout = TranscriptPresentation.layout(text: "", live: true)
    @State private var transcriptWordCount = 0
    @State private var liveTranscript = ""

    // Cohesive retrofuturistic obsidian + KITT crimson/amber/emerald instrument palette
    private let chassisTop = Color(red: 0.055, green: 0.058, blue: 0.072)
    private let chassisBottom = Color(red: 0.028, green: 0.030, blue: 0.038)
    private let crimson = Color(red: 1.0, green: 0.14, blue: 0.18)
    private let hotAmber = Color(red: 1.0, green: 0.66, blue: 0.24)
    private let warmDraft = Color(red: 0.99, green: 0.80, blue: 0.58)
    private let emerald = Color(red: 0.24, green: 0.88, blue: 0.56)

    private var recording: Bool { if case .recording = status { return true }; return false }
    private var processing: Bool { if case .processing = status { return true }; return false }
    private var isComplete: Bool { finalText != nil && !isEditing }
    private var transcript: String {
        if isEditing, let editableText { return editableText.wrappedValue }
        return finalText ?? liveTranscript
    }
    private var layout: TranscriptPresentation.Layout { cachedLayout }
    private var size: CGSize { layout.size }
    private var hasLiveWords: Bool { !liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var activeAccent: Color {
        if isEditing { return hotAmber }
        if isComplete { return emerald }
        if processing { return hotAmber }
        return crimson
    }

    private var fallbackLevels: [Double] {
        if reduceMotion { return Array(repeating: AudioLevelDisplay.clamped(audioLevel), count: 48) }
        return waveformSamples.isEmpty ? Array(repeating: 0, count: 48) : waveformSamples.map(AudioLevelDisplay.clamped)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.top, 14)

            HStack(alignment: .top, spacing: 18) {
                KITTVoicePanel(
                    meterState: meterState,
                    fallbackLevels: fallbackLevels,
                    active: recording,
                    processing: processing,
                    complete: isComplete,
                    editing: isEditing,
                    streaming: streaming,
                    recordingStartedAt: recordingStartedAt,
                    lastDuration: lastDuration,
                    wordCount: transcriptWordCount,
                    dictionaryHitCount: dictionaryHitCount
                )
                .frame(width: TranscriptPresentation.sideWidth, height: 184)

                transcriptBody
                    .frame(width: layout.textWidth, alignment: .topLeading)
            }
            .frame(height: layout.bodyHeight, alignment: .top)
            .padding(.horizontal, 20)
            .padding(.top, 12)

            bottomHairline
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background { chassisBackground }
        .overlay { chassisBezel }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
        .onHover { hovering in
            onHoverChanged?(hovering)
        }
        .onChange(of: finalText) { _, text in
            refreshLayout()
            animateCompletion(text != nil)
        }
        .onChange(of: isEditing) { _, editing in
            refreshLayout()
            if editing {
                DispatchQueue.main.async { editorFocused = true }
            }
        }
        .onChange(of: transcript) { _, _ in refreshLayout() }
        .onChange(of: availableSize) { _, _ in refreshLayout() }
        .onChange(of: stableText) { _, _ in liveTranscript = stableText + draftText }
        .onChange(of: draftText) { _, _ in liveTranscript = stableText + draftText }
        .onAppear {
            liveTranscript = stableText + draftText
            refreshLayout()
            if finalText != nil { animateCompletion(true) }
            if isEditing { editorFocused = true }
        }
    }

    // MARK: - Chassis Chrome

    private var chassisBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [chassisTop, chassisBottom], startPoint: .top, endPoint: .bottom))

            // Subtle ambient instrument bleed anchored behind the KITT voice cavity
            RadialGradient(
                colors: [activeAccent.opacity(recording || processing ? 0.13 : isComplete ? 0.09 : 0.07), .clear],
                center: UnitPoint(x: 0.18, y: 0.56),
                startRadius: 12,
                endRadius: 280
            )

            // Fine top specular sheen like smoked instrument glass
            LinearGradient(
                colors: [.white.opacity(0.045), .clear, .clear],
                startPoint: .top,
                endPoint: .center
            )
        }
    }

    private var chassisBezel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            .white.opacity(0.18),
                            activeAccent.opacity(completionGlow && isComplete ? 0.55 : 0.28),
                            .white.opacity(0.06)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .inset(by: 1)
                .stroke(.black.opacity(0.55), lineWidth: 0.75)
        }
    }

    private var bottomHairline: some View {
        Group {
            if isComplete {
                CountdownHairline(
                    startedAt: dismissStartedAt,
                    totalDuration: dismissTotalDuration,
                    remainingDuration: dismissRemainingDuration,
                    paused: isHovered,
                    glowActive: completionGlow,
                    reduceMotion: reduceMotion,
                    emerald: emerald,
                    amber: hotAmber
                )
            } else {
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                activeAccent.opacity(recording || processing ? 0.42 : 0.16),
                                .white.opacity(0.06),
                                .clear
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 1)
            }
        }
        .frame(height: 2)
    }

    // MARK: - Header

    private var headerTitle: String {
        if isEditing { return "Quick Edit" }
        if isComplete { return "Copied" }
        if recording { return "Listening" }
        if processing { return "Finalizing" }
        return "ScribeKitt"
    }

    private var headerSubtitle: String {
        if isEditing { return "⌘↩ Copy & Done · Esc Cancel" }
        if isComplete {
            if isHovered { return "Paused · Click text to edit or ⌘V to paste" }
            return "\(modelDisplayName) · Ready for ⌘V"
        }
        if processing { return "\(modelDisplayName) · Refining full audio" }
        if recording { return streaming ? "\(modelDisplayName) · Live preview" : "\(modelDisplayName) · Local" }
        return "\(modelDisplayName) · Local"
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: onPrimaryAction) {
                ZStack {
                    Circle()
                        .fill(activeAccent.opacity(isComplete ? 0.16 : 0.12))
                    Circle()
                        .stroke(activeAccent.opacity(0.40), lineWidth: 1)
                    Image(systemName: headerIconName)
                        .font(.system(size: isComplete ? 12 : 10, weight: .bold))
                        .foregroundStyle(activeAccent)
                        .scaleEffect(isComplete && !completionGlow && !reduceMotion ? 0.65 : 1)
                }
                .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .disabled(processing || isComplete || isEditing)
            .help(recording ? "Stop recording" : "Start recording")
            .accessibilityLabel(isComplete ? "Copied" : recording ? "Stop recording" : "Start recording")

            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                Text(headerSubtitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isComplete {
                HStack(spacing: 6) {
                    if let onBeginEdit {
                        headerPillButton(title: "Edit", icon: "pencil", accent: hotAmber, action: onBeginEdit)
                    }
                    if let onRecopy {
                        headerPillButton(
                            title: copiedFeedback ? "Copied" : "Copy",
                            icon: copiedFeedback ? "checkmark" : "doc.on.doc",
                            accent: emerald
                        ) {
                            onRecopy()
                            copiedFeedback = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.2))
                                copiedFeedback = false
                            }
                        }
                    }
                }
            } else if processing {
                ProgressView()
                    .controlSize(.small)
                    .tint(hotAmber)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.38))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.04), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss recorder")
        }
    }

    private var headerIconName: String {
        if isEditing { return "pencil" }
        if isComplete { return "checkmark" }
        if recording { return "stop.fill" }
        return "waveform"
    }

    private func headerPillButton(title: String, icon: String, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.86))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().stroke(accent.opacity(0.32), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Transcript & Inline Editor

    private var transcriptBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isEditing, let editableText {
                inlineEditor(binding: editableText)
            } else if !layout.text.isEmpty {
                transcriptText
                    .font(.system(size: 15, weight: .regular))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isComplete {
                            onBeginEdit?()
                        }
                    }
                    .help(isComplete ? "Click to edit transcript before pasting" : "")
            } else {
                Text(emptyPlaceholder)
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .foregroundStyle(.white.opacity(0.40))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isEditing {
                if layout.isTruncated {
                    Text(finalText == nil
                         ? "Showing the latest words · the final pass includes everything"
                         : "Display limit reached · complete text is on your clipboard")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.46))
                } else if previewProblem != nil, hasLiveWords, finalText == nil {
                    Text("Live preview paused · final transcription continues")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.46))
                } else if isComplete, dictionaryHitCount > 0 {
                    HStack(spacing: 5) {
                        Image(systemName: "character.book.closed.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(hotAmber.opacity(0.85))
                        Text("Dictionary applied \(dictionaryHitCount) \(dictionaryHitCount == 1 ? "fix" : "fixes")")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }
            }
        }
    }

    private func inlineEditor(binding: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            TextEditor(text: binding)
                .font(.system(size: 15))
                .lineSpacing(3.5)
                .foregroundStyle(.white.opacity(0.95))
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 118, maxHeight: max(118, layout.bodyHeight - 76))
                .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(hotAmber.opacity(0.42), lineWidth: 1)
                )

            if let suggestion = dictionarySuggestion {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hotAmber)
                    Text("“\(suggestion.heardAs)” → “\(suggestion.replaceWith)”")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Button {
                        onAcceptDictionarySuggestion?()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .bold))
                            Text("Remember")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.black.opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(hotAmber, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Always replace “\(suggestion.heardAs)” with “\(suggestion.replaceWith)”")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(hotAmber.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(hotAmber.opacity(0.28), lineWidth: 0.75)
                )
            } else if let saved = dictionarySavedBanner {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(emerald)
                    Text(saved)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(emerald.opacity(0.92))
                }
            }

            HStack(spacing: 8) {
                Button("Cancel") { onCancelEdit?() }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.06), in: Capsule())
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])

                Spacer()

                Button {
                    onCommitEdit?()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(.system(size: 10))
                        Text("Copy & Done")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("⌘↩")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .opacity(0.75)
                    }
                    .foregroundStyle(.black.opacity(0.92))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(emerald, in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private var emptyPlaceholder: String {
        if let previewProblem { return previewProblem }
        if preparingPreview { return "Warming live preview…" }
        if processing { return "Refining your full transcript…" }
        if streaming { return "Speak naturally — your words appear live here." }
        return "Speak naturally. Your complete transcript will appear when you stop."
    }

    private var transcriptText: Text {
        guard finalText == nil else {
            return Text(layout.text).foregroundColor(.white.opacity(0.95))
        }
        guard !layout.isTruncated else {
            return Text(layout.text).foregroundColor(warmDraft.opacity(0.88))
        }
        let trimmedStable = stableText.drop(while: { $0.isWhitespace })
        let rawBoundary = min(trimmedStable.count, layout.text.count)
        let boundary = Self.wordSafeBoundary(in: layout.text, proposedOffset: rawBoundary)
        let splitIdx = layout.text.index(layout.text.startIndex, offsetBy: boundary)
        let settledPart = String(layout.text[..<splitIdx])
        let draftPart = String(layout.text[splitIdx...])
        return Text(settledPart).foregroundColor(.white.opacity(0.94))
            + Text(draftPart).foregroundColor(warmDraft.opacity(0.82))
    }

    /// Snaps the stable/draft color boundary back to whitespace so live words
    /// never split mid-word into two different colors.
    internal static func wordSafeBoundary(in text: String, proposedOffset: Int) -> Int {
        guard proposedOffset > 0, proposedOffset < text.count else {
            return max(0, min(proposedOffset, text.count))
        }
        let idx = text.index(text.startIndex, offsetBy: proposedOffset)
        let prevIdx = text.index(before: idx)
        if text[idx].isWhitespace || text[prevIdx].isWhitespace {
            return proposedOffset
        }
        // Walk back to the start of the straddled word so the entire active word stays tinted as draft.
        var cursor = prevIdx
        var steps = proposedOffset - 1
        while steps > 0 && !text[cursor].isWhitespace {
            cursor = text.index(before: cursor)
            steps -= 1
        }
        return text[cursor].isWhitespace ? steps + 1 : 0
    }

    private func refreshLayout() {
        cachedLayout = TranscriptPresentation.layout(
            text: transcript,
            live: finalText == nil,
            available: availableSize,
            editing: isEditing
        )
        transcriptWordCount = transcript.split(whereSeparator: { $0.isWhitespace }).count
    }

    private func animateCompletion(_ complete: Bool) {
        completionGlow = false
        guard complete else { return }
        if reduceMotion {
            completionGlow = true
        } else {
            withAnimation(.easeOut(duration: 0.35)) { completionGlow = true }
        }
    }
}

// MARK: - Countdown Hairline

private struct CountdownHairline: View {
    let startedAt: Date?
    let totalDuration: TimeInterval
    let remainingDuration: TimeInterval
    let paused: Bool
    let glowActive: Bool
    let reduceMotion: Bool
    let emerald: Color
    let amber: Color

    var body: some View {
        let shouldTick = !paused && !reduceMotion && startedAt != nil && totalDuration > 0
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldTick)) { context in
            let fraction = progress(at: context.date)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.07))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [emerald.opacity(0.35), emerald, paused ? amber : emerald.opacity(0.85)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(0, geo.size.width * fraction))
                }
            }
        }
    }

    private func progress(at now: Date) -> CGFloat {
        guard totalDuration > 0 else { return glowActive ? 1 : 0 }
        guard let startedAt, !paused else {
            return CGFloat(min(1, max(0, remainingDuration / totalDuration)))
        }
        let elapsed = now.timeIntervalSince(startedAt)
        let left = max(0, remainingDuration - elapsed)
        return CGFloat(min(1, max(0, left / totalDuration)))
    }
}

// MARK: - Audio Level Helpers (Retained for test compatibility)

internal enum AudioLevelDisplay {
    static func clamped(_ value: Float) -> Double {
        guard value.isFinite else { return 0 }
        return Double(min(1, max(0, value)))
    }
    static func isLit(index: Int, count: Int, level: Double) -> Bool {
        level > Double(index) / Double(count)
    }
}

// MARK: - Retrofuturistic KITT Voice Panel

/// Classic Knight Rider KITT 3-column LED faceplate upgraded with live 3-band spectral physics,
/// peak-hold LEDs, a layered harmonic oscilloscope wave ribbon, and a Larson scanner during finalizing.
private struct KITTVoicePanel: View {
    let meterState: AudioMeterState?
    let fallbackLevels: [Double]
    let active: Bool
    let processing: Bool
    let complete: Bool
    let editing: Bool
    let streaming: Bool
    let recordingStartedAt: Date?
    let lastDuration: TimeInterval?
    let wordCount: Int
    let dictionaryHitCount: Int

    private let amber = Color(red: 1.0, green: 0.67, blue: 0.24)
    private let crimson = Color(red: 1.0, green: 0.14, blue: 0.18)
    private let emerald = Color(red: 0.24, green: 0.88, blue: 0.56)

    var body: some View {
        VStack(spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                VStack(spacing: 8) {
                    legend("MIC", color: amber, lit: active)
                    legend("LIVE", color: crimson, lit: streaming && active)
                    legend("DICT", color: amber, lit: dictionaryHitCount > 0)
                    legend("LOCAL", color: amber, lit: true, subdued: true)
                }

                voiceCavity
                    .frame(width: 72, height: 136)

                VStack(spacing: 8) {
                    timerLegend
                    legend("\(wordCount) W", color: amber, lit: wordCount > 0)
                    legend("SCAN", color: crimson, lit: processing)
                    legend("COPY", color: emerald, lit: complete)
                }
            }

            nameplate
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.024, green: 0.025, blue: 0.032), Color(red: 0.012, green: 0.013, blue: 0.018)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 0.85)
        )
    }

    @ViewBuilder
    private var voiceCavity: some View {
        if let meterState {
            ObservedKITTVoiceWave(
                meterState: meterState,
                active: active,
                processing: processing,
                complete: complete
            )
        } else {
            RetroKITTVoiceWave(
                lowBand: fallbackBand(offset: 2, scale: 0.82),
                midBand: fallbackBand(offset: 1, scale: 1.0),
                highBand: fallbackBand(offset: 4, scale: 0.74),
                waveform: syntheticWaveform(from: fallbackLevels),
                active: active,
                processing: processing,
                complete: complete
            )
        }
    }

    private func fallbackBand(offset: Int, scale: Double) -> Double {
        guard active, !fallbackLevels.isEmpty else { return 0 }
        let slice = fallbackLevels.suffix(offset)
        let avg = slice.reduce(0, +) / Double(slice.count)
        return min(1, max(0, avg * scale))
    }

    private func syntheticWaveform(from levels: [Double]) -> [Float] {
        guard active else { return Array(repeating: 0, count: 32) }
        let amp = levels.last ?? 0
        return (0..<32).map { idx in
            let x = Double(idx) / 31.0
            let envelope = sin(x * .pi)
            let wave = sin(x * .pi * 5.2 + 0.4) * 0.65 + sin(x * .pi * 11.4) * 0.35
            return Float(wave * envelope * amp * 0.9)
        }
    }

    private var timerLegend: some View {
        let showLive = active && recordingStartedAt != nil
        let formattedFrozen = lastDuration.map(Self.formatDuration)
        let lit = showLive || formattedFrozen != nil
        return Group {
            if showLive, let started = recordingStartedAt {
                Text(started, style: .timer).monospacedDigit()
            } else if let formattedFrozen {
                Text(formattedFrozen).monospacedDigit()
            } else {
                Text("0:00").monospacedDigit()
            }
        }
        .font(.system(size: 8, weight: .heavy, design: .monospaced))
        .foregroundStyle(lit ? Color.black.opacity(0.92) : amber.opacity(0.36))
        .frame(width: 44, height: 18)
        .background(amber.opacity(lit ? 0.86 : 0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(amber.opacity(lit ? 0.35 : 0.11), lineWidth: 0.6)
        )
        .shadow(color: lit ? amber.opacity(0.28) : .clear, radius: 4, y: 0)
        .accessibilityLabel(showLive ? "Elapsed recording time" : "Recording duration")
    }

    private var nameplate: some View {
        let color: Color = editing ? amber : complete ? emerald : processing ? amber : crimson
        let label: String = editing ? "EDIT MODE" : complete ? "COPIED · ⌘V" : processing ? "SCANNING" : active ? "VOICE ACTIVE" : "STANDBY"
        return Text(label)
            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
            .tracking(1.3)
            .foregroundStyle(color.opacity(0.92))
            .frame(maxWidth: .infinity)
            .frame(height: 19)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(color.opacity(0.26), lineWidth: 0.75)
            )
    }

    private func legend(_ text: String, color: Color, lit: Bool, subdued: Bool = false) -> some View {
        let bgOpacity: Double = lit ? (subdued ? 0.14 : 0.86) : 0.06
        let fgColor: Color = lit ? (subdued ? color.opacity(0.76) : Color.black.opacity(0.92)) : color.opacity(0.34)
        return Text(text)
            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
            .tracking(0.4)
            .foregroundStyle(fgColor)
            .frame(width: 44, height: 18)
            .background(color.opacity(bgOpacity), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(color.opacity(lit ? (subdued ? 0.24 : 0.35) : 0.10), lineWidth: 0.6)
            )
            .shadow(color: lit && !subdued ? color.opacity(0.30) : .clear, radius: 4, y: 0)
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Subscribes to `AudioMeterState` locally so high-FPS audio updates stay isolated from `FloatingRecorderView`.
private struct ObservedKITTVoiceWave: View {
    @ObservedObject var meterState: AudioMeterState
    let active: Bool
    let processing: Bool
    let complete: Bool

    var body: some View {
        RetroKITTVoiceWave(
            lowBand: Double(meterState.lowBand),
            midBand: Double(meterState.midBand),
            highBand: Double(meterState.highBand),
            waveform: meterState.waveform,
            active: active,
            processing: processing,
            complete: complete
        )
    }
}

/// Retrofuturistic KITT Voice Modulator:
/// - Recessed smoked acrylic lens with subtle CRT scanline sheen
/// - Real-time glowing crimson-amber harmonic oscilloscope wave ribbon
/// - 3-column symmetric LED matrix driven by real Low/Mid/High vocal bands with peak-hold pips
/// - Iconic Knight Rider Larson scanner sweep during Finalizing
internal struct RetroKITTVoiceWave: View {
    let lowBand: Double
    let midBand: Double
    let highBand: Double
    let waveform: [Float]
    let active: Bool
    let processing: Bool
    let complete: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var smoothBands: [Double] = [0, 0, 0]
    @State private var peakBands: [Double] = [0, 0, 0]
    @State private var peakHoldTicks: [Int] = [0, 0, 0]
    @State private var lastUpdateTime: TimeInterval = 0

    private var shouldAnimate: Bool {
        !reduceMotion && (active || processing)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimate)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let displayedBands = resolvedBands(at: t)
            let displayedPeaks = active ? (shouldAnimate ? peakBands : displayedBands) : [0, 0, 0]

            Canvas { context, size in
                drawLensHousing(in: &context, size: size)
                drawLEDMatrix(in: &context, size: size, time: t, bands: displayedBands, peaks: displayedPeaks)
                drawHarmonicWave(in: &context, size: size, time: t, bands: displayedBands)
                drawGlassOverlay(in: &context, size: size)
            }
            .onChange(of: timeline.date) { _, newDate in
                advancePhysics(now: newDate.timeIntervalSinceReferenceDate)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.white.opacity(0.09), lineWidth: 0.75)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("KITT voice modulator")
    }

    private func resolvedBands(at t: TimeInterval) -> [Double] {
        if processing {
            // Iconic Knight Rider Larson scanner sweep across the 3 columns
            let sweep = (sin(t * 4.6) + 1.0) * 0.5 // 0...1 left to right
            let positions = [0.0, 0.5, 1.0]
            return positions.map { pos in
                let dist = abs(sweep - pos)
                let pulse = max(0, 1.0 - dist * 1.65)
                return 0.12 + pow(pulse, 1.8) * 0.78
            }
        }
        guard active else { return [0, 0, 0] }
        let raw = [lowBand, midBand, highBand]
        if shouldAnimate && lastUpdateTime > 0 {
            return smoothBands
        }
        return raw
    }

    private func advancePhysics(now: TimeInterval) {
        guard active else {
            smoothBands = [0, 0, 0]
            peakBands = [0, 0, 0]
            peakHoldTicks = [0, 0, 0]
            lastUpdateTime = 0
            return
        }
        let targets = [lowBand, midBand, highBand]
        var nextSmooth = smoothBands
        var nextPeak = peakBands
        var nextHold = peakHoldTicks

        for i in 0..<3 {
            let target = min(1, max(0, targets[i]))
            // Fast LED attack, natural phosphor decay
            let rate = target > nextSmooth[i] ? 0.44 : 0.16
            nextSmooth[i] += (target - nextSmooth[i]) * rate
            if nextSmooth[i] < 0.005 { nextSmooth[i] = 0 }

            // Floating symmetric peak-hold pips (~200 ms hold, gentle drift down)
            if nextSmooth[i] >= nextPeak[i] {
                nextPeak[i] = nextSmooth[i]
                nextHold[i] = 12
            } else if nextHold[i] > 0 {
                nextHold[i] -= 1
            } else {
                nextPeak[i] = max(nextSmooth[i], nextPeak[i] - 0.028)
            }
        }
        smoothBands = nextSmooth
        peakBands = nextPeak
        peakHoldTicks = nextHold
        lastUpdateTime = now
    }

    private func drawLensHousing(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        context.fill(
            Path(rect),
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.015, green: 0.014, blue: 0.020),
                    Color(red: 0.030, green: 0.014, blue: 0.018),
                    Color(red: 0.012, green: 0.012, blue: 0.016)
                ]),
                startPoint: CGPoint(x: size.width * 0.5, y: 0),
                endPoint: CGPoint(x: size.width * 0.5, y: size.height)
            )
        )

        // Subtle side calibration rails
        let railColor = (complete ? Color(red: 0.24, green: 0.88, blue: 0.56) : Color(red: 1.0, green: 0.14, blue: 0.18))
            .opacity(0.16)
        for x in [3.5, size.width - 4.5] {
            context.fill(Path(CGRect(x: x, y: 6, width: 1, height: size.height - 12)), with: .color(railColor))
            for step in 0...6 {
                let y = 10 + (size.height - 20) * (Double(step) / 6.0)
                let tickX = x < size.width * 0.5 ? x + 1 : x - 2.5
                context.fill(Path(CGRect(x: tickX, y: y, width: 2.5, height: 0.8)), with: .color(railColor))
            }
        }
    }

    private func drawHarmonicWave(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, bands: [Double]) {
        let midY = size.height * 0.5
        let crimson = Color(red: 1.0, green: 0.14, blue: 0.18)
        let amber = Color(red: 1.0, green: 0.68, blue: 0.26)
        let emerald = Color(red: 0.24, green: 0.88, blue: 0.56)

        if complete {
            // Calm emerald baseline confirmation trace
            var line = Path()
            line.move(to: CGPoint(x: 6, y: midY))
            line.addLine(to: CGPoint(x: size.width - 6, y: midY))
            context.stroke(line, with: .color(emerald.opacity(0.22)), lineWidth: 4)
            context.stroke(line, with: .color(emerald.opacity(0.75)), lineWidth: 1.2)
            return
        }

        if processing {
            // Sweeping Larson scanner light beam across the center horizon
            let sweep = (sin(time * 4.6) + 1.0) * 0.5
            let beamX = 8 + sweep * (size.width - 16)
            let beamRect = CGRect(x: 4, y: midY - 18, width: size.width - 8, height: 36)
            context.fill(
                Path(beamRect),
                with: .radialGradient(
                    Gradient(colors: [amber.opacity(0.32), crimson.opacity(0.18), .clear]),
                    center: CGPoint(x: beamX, y: midY),
                    startRadius: 1,
                    endRadius: 34
                )
            )
            var scanLine = Path()
            let count = 28
            for i in 0..<count {
                let u = Double(i) / Double(count - 1)
                let x = 6 + u * (size.width - 12)
                let dist = abs(u - sweep)
                let bell = exp(-dist * dist * 24.0)
                let y = midY + sin(u * .pi * 8 - time * 12) * 10.0 * bell
                if i == 0 { scanLine.move(to: CGPoint(x: x, y: y)) }
                else { scanLine.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(scanLine, with: .color(crimson.opacity(0.30)), lineWidth: 4)
            context.stroke(scanLine, with: .color(amber.opacity(0.88)), lineWidth: 1.3)
            return
        }

        guard active else { return }

        let energy = max(bands[0], max(bands[1], bands[2]))
        let samples = waveform.isEmpty ? Array(repeating: Float(0), count: 32) : waveform
        let count = samples.count
        let amplitude = size.height * 0.34
        let breath = reduceMotion ? 0.0 : sin(time * 3.1) * 1.4

        func makeWavePath(phaseShift: Double, scale: Double) -> Path {
            var path = Path()
            for i in 0..<count {
                let u = Double(i) / Double(max(1, count - 1))
                let x = 5 + u * (size.width - 10)
                let window = sin(u * .pi) // tapered edges inside the bezel
                let rawSample = Double(samples[i])
                let harmonic = sin(u * .pi * 6.0 + time * 9.0 + phaseShift) * (0.04 + energy * 0.14)
                let yOffset = (rawSample * 0.85 + harmonic) * amplitude * window * scale + breath * window
                let point = CGPoint(x: x, y: midY + yOffset)
                if i == 0 {
                    path.move(to: point)
                } else {
                    let prevU = Double(i - 1) / Double(max(1, count - 1))
                    let prevX = 5 + prevU * (size.width - 10)
                    let prevWindow = sin(prevU * .pi)
                    let prevSample = Double(samples[i - 1])
                    let prevHarmonic = sin(prevU * .pi * 6.0 + time * 9.0 + phaseShift) * (0.04 + energy * 0.14)
                    let prevY = midY + (prevSample * 0.85 + prevHarmonic) * amplitude * prevWindow * scale + breath * prevWindow
                    let mid = CGPoint(x: (prevX + x) * 0.5, y: (prevY + point.y) * 0.5)
                    path.addQuadCurve(to: mid, control: CGPoint(x: prevX, y: prevY))
                    if i == count - 1 {
                        path.addLine(to: point)
                    }
                }
            }
            return path
        }

        let primaryWave = makeWavePath(phaseShift: 0, scale: 1.0)
        let echoWave = makeWavePath(phaseShift: 1.4, scale: -0.58)

        // Secondary echo ribbon
        context.stroke(
            echoWave,
            with: .color(crimson.opacity(0.28 + energy * 0.22)),
            style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
        )
        // Outer phosphor glow
        context.stroke(
            primaryWave,
            with: .color(crimson.opacity(0.26 + energy * 0.26)),
            style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
        )
        // Razor-sharp incandescent core filament
        context.stroke(
            primaryWave,
            with: .linearGradient(
                Gradient(colors: [crimson.opacity(0.65), amber.opacity(0.95), crimson.opacity(0.65)]),
                startPoint: CGPoint(x: 6, y: midY),
                endPoint: CGPoint(x: size.width - 6, y: midY)
            ),
            style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawLEDMatrix(
        in context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        bands: [Double],
        peaks: [Double]
    ) {
        let rows = 18
        let halfRows = rows / 2
        let colWidth = 14.0
        let gap = 5.5
        let totalWidth = colWidth * 3 + gap * 2
        let originX = (size.width - totalWidth) * 0.5
        let crimson = Color(red: 1.0, green: 0.08, blue: 0.11)
        let hotCore = Color(red: 1.0, green: 0.52, blue: 0.22)
        let deepRuby = Color(red: 0.68, green: 0.02, blue: 0.06)

        let idleBreath = active && !processing ? (0.08 + (reduceMotion ? 0 : (sin(time * 3.4) + 1.0) * 0.04)) : 0.0

        for col in 0..<3 {
            let colHeight = size.height * (col == 1 ? 0.90 : 0.78)
            let topY = (size.height - colHeight) * 0.5
            let pitch = colHeight / Double(rows)
            let x = originX + Double(col) * (colWidth + gap)

            let rawStrength = max(bands[col], col == 1 ? idleBreath : 0)
            let strength = pow(min(1, max(0, rawStrength)), 0.92)
            let litPairs = (active || processing) ? Int((strength * Double(halfRows)).rounded()) : 0
            let peakPairs = active ? Int((pow(min(1, max(0, peaks[col])), 0.92) * Double(halfRows)).rounded()) : 0

            // Column phosphor bloom onto dark acrylic
            if litPairs > 0 {
                let glowHeight = max(24, Double(litPairs * 2) * pitch + 24)
                let glowRect = CGRect(
                    x: x - 11,
                    y: (size.height - glowHeight) * 0.5,
                    width: colWidth + 22,
                    height: glowHeight
                )
                context.fill(
                    Path(ellipseIn: glowRect),
                    with: .radialGradient(
                        Gradient(colors: [crimson.opacity(0.24 * strength), .clear]),
                        center: CGPoint(x: x + colWidth * 0.5, y: size.height * 0.5),
                        startRadius: 1,
                        endRadius: glowHeight * 0.55
                    )
                )
            }

            let centerRow = Double(rows - 1) * 0.5
            for row in 0..<rows {
                let distFromCenter = abs(Double(row) - centerRow)
                let pairIndex = Int(floor(distFromCenter)) + 1 // 1 (innermost) ... halfRows (outermost)
                let isLit = pairIndex <= litPairs
                let isPeakCap = !isLit && peakPairs > 1 && pairIndex == peakPairs

                let segRect = CGRect(
                    x: x,
                    y: topY + Double(row) * pitch + 0.7,
                    width: colWidth,
                    height: max(1.5, pitch - 1.7)
                )
                let path = Path(roundedRect: segRect, cornerRadius: 0.9)

                if isLit {
                    // Inner segments burn hotter (crimson -> warm orange-amber at strong speech)
                    let centerHeat = max(0, 1.0 - Double(pairIndex - 1) / Double(halfRows))
                    let topColor = (centerHeat * strength > 0.45) ? hotCore : Color(red: 1.0, green: 0.28, blue: 0.22)
                    var cell = context
                    cell.opacity = 0.80 + 0.20 * strength
                    cell.fill(
                        path,
                        with: .linearGradient(
                            Gradient(colors: [topColor, crimson, deepRuby]),
                            startPoint: CGPoint(x: segRect.midX, y: segRect.minY),
                            endPoint: CGPoint(x: segRect.midX, y: segRect.maxY)
                        )
                    )
                } else if isPeakCap {
                    // Floating peak-hold LED segment
                    var cap = context
                    cap.opacity = 0.85
                    cap.fill(path, with: .color(hotCore))
                } else {
                    // Unlit smoked-ruby LED cell
                    context.fill(path, with: .color(crimson.opacity(0.065)))
                }
            }
        }
    }

    private func drawGlassOverlay(in context: inout GraphicsContext, size: CGSize) {
        // Ultra-subtle CRT micro-scanlines
        var y = 2.0
        while y < size.height {
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.6)), with: .color(.black.opacity(0.18)))
            y += 3.0
        }

        // Smoked acrylic top-left diagonal glass reflection
        var sheen = Path()
        sheen.move(to: CGPoint(x: 0, y: 0))
        sheen.addLine(to: CGPoint(x: size.width * 0.72, y: 0))
        sheen.addLine(to: CGPoint(x: 0, y: size.height * 0.42))
        sheen.closeSubpath()
        context.fill(
            sheen,
            with: .linearGradient(
                Gradient(colors: [.white.opacity(0.055), .clear]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width * 0.4, y: size.height * 0.3)
            )
        )
    }
}

/// Backward-compatible wrapper retained for any preview/test referencing `VoiceRibbon`.
internal struct VoiceRibbon: View {
    let levels: [Double]
    let active: Bool

    var body: some View {
        RetroKITTVoiceWave(
            lowBand: active ? (levels.suffix(2).reduce(0, +) / Double(max(1, levels.suffix(2).count))) * 0.8 : 0,
            midBand: active ? (levels.last ?? 0) : 0,
            highBand: active ? (levels.suffix(3).reduce(0, +) / Double(max(1, levels.suffix(3).count))) * 0.75 : 0,
            waveform: [],
            active: active,
            processing: false,
            complete: false
        )
    }
}
