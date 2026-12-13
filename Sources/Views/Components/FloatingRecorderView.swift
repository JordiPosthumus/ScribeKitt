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
        .onContinuousHover { phase in
            switch phase {
            case .active:
                onHoverChanged?(true)
            case .ended:
                onHoverChanged?(false)
            }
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
    private let electricCyan = Color(red: 0.34, green: 0.93, blue: 1.0)

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 5) {
                VStack(spacing: 7) {
                    legend("MIC", color: amber, lit: active)
                    legend("LIVE", color: electricCyan, lit: streaming && active)
                    legend("DICT", color: amber, lit: dictionaryHitCount > 0)
                    legend("LOC", color: amber, lit: true, subdued: true)
                }

                voiceCavity
                    .frame(width: 96, height: 138)

                VStack(spacing: 7) {
                    timerLegend
                    legend("\(wordCount)W", color: amber, lit: wordCount > 0)
                    legend("SCAN", color: crimson, lit: processing)
                    legend("COPY", color: emerald, lit: complete)
                }
            }

            nameplate
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 7)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.022, green: 0.024, blue: 0.032), Color(red: 0.010, green: 0.011, blue: 0.016)],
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
        .font(.system(size: 8, weight: .bold, design: .monospaced))
        .foregroundStyle(lit ? amber.opacity(0.96) : amber.opacity(0.24))
        .frame(width: 38, height: 18)
        .background(amber.opacity(lit ? 0.15 : 0.035), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(amber.opacity(lit ? 0.45 : 0.08), lineWidth: 0.7)
        )
        .accessibilityLabel(showLive ? "Elapsed recording time" : "Recording duration")
    }

    private var nameplate: some View {
        let color: Color = editing ? amber : complete ? emerald : processing ? amber : active ? electricCyan : crimson
        let label: String = editing ? "EDIT MODE" : complete ? "COPIED · ⌘V" : processing ? "SCANNING" : active ? "VOICE ACTIVE" : "STANDBY"
        return Text(label)
            .font(.system(size: 8, weight: .heavy, design: .monospaced))
            .tracking(1.4)
            .foregroundStyle(color.opacity(0.90))
            .frame(maxWidth: .infinity)
            .frame(height: 18)
            .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(color.opacity(0.24), lineWidth: 0.7)
            )
    }

    private func legend(_ text: String, color: Color, lit: Bool, subdued: Bool = false) -> some View {
        let bgOpacity: Double = lit ? (subdued ? 0.06 : 0.15) : 0.03
        let strokeOpacity: Double = lit ? (subdued ? 0.18 : 0.48) : 0.08
        let fgColor: Color = lit ? (subdued ? color.opacity(0.55) : color.opacity(0.96)) : color.opacity(0.22)
        return HStack(spacing: 3) {
            Circle()
                .fill(lit ? color.opacity(subdued ? 0.50 : 1.0) : color.opacity(0.14))
                .frame(width: 3.5, height: 3.5)
                .shadow(color: lit && !subdued ? color.opacity(0.8) : .clear, radius: 2.5)
            Text(text)
                .font(.system(size: 7.2, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(fgColor)
        .frame(width: 38, height: 18)
        .background(color.opacity(bgOpacity), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(color.opacity(strokeOpacity), lineWidth: 0.7)
        )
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
                    Color(red: 0.012, green: 0.013, blue: 0.020),
                    Color(red: 0.022, green: 0.016, blue: 0.026),
                    Color(red: 0.010, green: 0.011, blue: 0.018)
                ]),
                startPoint: CGPoint(x: size.width * 0.5, y: 0),
                endPoint: CGPoint(x: size.width * 0.5, y: size.height)
            )
        )

        // Subtle center horizon reference line & side calibration ticks
        let midY = size.height * 0.5
        let horizonColor = Color.white.opacity(0.05)
        context.fill(Path(CGRect(x: 6, y: midY - 0.35, width: size.width - 12, height: 0.7)), with: .color(horizonColor))

        let railColor = (complete ? Color(red: 0.24, green: 0.88, blue: 0.56) : Color(red: 0.34, green: 0.93, blue: 1.0))
            .opacity(0.16)
        for x in [3.0, size.width - 4.0] {
            context.fill(Path(CGRect(x: x, y: 7, width: 0.8, height: size.height - 14)), with: .color(railColor))
            for step in 0...6 {
                let y = 11 + (size.height - 22) * (Double(step) / 6.0)
                let tickX = x < size.width * 0.5 ? x + 0.8 : x - 2.4
                context.fill(Path(CGRect(x: tickX, y: y, width: 2.4, height: 0.7)), with: .color(railColor))
            }
        }
    }

    private func drawHarmonicWave(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, bands: [Double]) {
        let midY = size.height * 0.5
        let electricCyan = Color(red: 0.28, green: 0.94, blue: 1.0)
        let deepCyan = Color(red: 0.10, green: 0.68, blue: 0.98)
        let solarAmber = Color(red: 1.0, green: 0.74, blue: 0.28)
        let hotWhite = Color(red: 0.96, green: 0.99, blue: 1.0)
        let crimson = Color(red: 1.0, green: 0.16, blue: 0.22)
        let emerald = Color(red: 0.24, green: 0.88, blue: 0.56)

        if complete {
            var line = Path()
            line.move(to: CGPoint(x: 7, y: midY))
            line.addLine(to: CGPoint(x: size.width - 7, y: midY))
            context.stroke(line, with: .color(emerald.opacity(0.26)), lineWidth: 5)
            context.stroke(line, with: .color(emerald.opacity(0.90)), lineWidth: 1.4)
            return
        }

        if processing {
            // Sweeping Larson scanner light beam + crisp vector phosphor trace
            let sweep = (sin(time * 4.6) + 1.0) * 0.5
            let beamX = 10 + sweep * (size.width - 20)
            let beamRect = CGRect(x: 4, y: midY - 24, width: size.width - 8, height: 48)
            context.fill(
                Path(beamRect),
                with: .radialGradient(
                    Gradient(colors: [electricCyan.opacity(0.32), crimson.opacity(0.16), .clear]),
                    center: CGPoint(x: beamX, y: midY),
                    startRadius: 1,
                    endRadius: 40
                )
            )
            var scanLine = Path()
            let points = 72
            for i in 0..<points {
                let u = Double(i) / Double(points - 1)
                let x = 6 + u * (size.width - 12)
                let dist = abs(u - sweep)
                let bell = exp(-dist * dist * 26.0)
                let y = midY + sin(u * .pi * 10 - time * 13) * 12.0 * bell
                if i == 0 { scanLine.move(to: CGPoint(x: x, y: y)) }
                else { scanLine.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(scanLine, with: .color(electricCyan.opacity(0.32)), lineWidth: 4.5)
            context.stroke(scanLine, with: .color(hotWhite.opacity(0.92)), lineWidth: 1.4)
            return
        }

        guard active else { return }

        let low = bands[0]
        let mid = bands[1]
        let high = bands[2]
        let energy = max(low, max(mid, high))

        // Soft dark horizon contrast veil right behind the wave so it pops cleanly over the ruby bars
        let veilHeight = 26.0 + energy * 24.0
        let veilRect = CGRect(x: 0, y: midY - veilHeight * 0.5, width: size.width, height: veilHeight)
        context.fill(
            Path(veilRect),
            with: .linearGradient(
                Gradient(colors: [.clear, .black.opacity(0.42), .clear]),
                startPoint: CGPoint(x: size.width * 0.5, y: veilRect.minY),
                endPoint: CGPoint(x: size.width * 0.5, y: veilRect.maxY)
            )
        )

        // Smooth 3-tap low-pass filtered waveform so spikes become liquid analog curves
        let rawSamples = waveform.isEmpty ? Array(repeating: Float(0), count: 32) : waveform
        let sampleCount = rawSamples.count
        var smoothed = Array(repeating: 0.0, count: sampleCount)
        for i in 0..<sampleCount {
            let prev = Double(rawSamples[max(0, i - 1)])
            let curr = Double(rawSamples[i])
            let next = Double(rawSamples[min(sampleCount - 1, i + 1)])
            smoothed[i] = prev * 0.25 + curr * 0.50 + next * 0.25
        }

        func sampleWaveform(at u: Double) -> Double {
            guard sampleCount > 1 else { return 0 }
            let pos = min(Double(sampleCount - 1), max(0, u * Double(sampleCount - 1)))
            let idx0 = Int(floor(pos))
            let idx1 = min(sampleCount - 1, idx0 + 1)
            let frac = pos - Double(idx0)
            let smoothFrac = frac * frac * (3 - 2 * frac) // Hermite smoothstep
            return smoothed[idx0] * (1 - smoothFrac) + smoothed[idx1] * smoothFrac
        }

        let resolution = 88
        let maxAmp = size.height * 0.35
        let phase = reduceMotion ? 0.8 : time

        func buildRibbon(freq: Double, speed: Double, phaseOffset: Double, waveWeight: Double, harmonicWeight: Double, scale: Double) -> Path {
            var path = Path()
            for i in 0..<resolution {
                let u = Double(i) / Double(resolution - 1)
                let x = 5.5 + u * (size.width - 11.0)
                // Raised-sine envelope pins both ends smoothly to the center horizon
                let envelope = pow(sin(u * .pi), 1.15)
                let pcmVal = sampleWaveform(at: u) * waveWeight
                let carrier = sin(u * .pi * freq - phase * speed + phaseOffset) * harmonicWeight
                let idleShimmer = sin(u * .pi * 3.0 + phase * 2.6 + phaseOffset) * 0.028
                let y = midY + (pcmVal + carrier + idleShimmer) * maxAmp * envelope * scale
                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            return path
        }

        // Ribbon 3 (Back): Warm solar-amber counter-harmonic driven by low/high vocal warmth
        let amberRibbon = buildRibbon(
            freq: 4.5,
            speed: 5.4,
            phaseOffset: 2.1,
            waveWeight: 0.45,
            harmonicWeight: 0.05 + (low * 0.16 + high * 0.12),
            scale: -0.72
        )
        // Ribbon 2 (Mid): Deep electric-cyan harmonic echo driven by sibilance & consonants
        let cyanEchoRibbon = buildRibbon(
            freq: 6.5,
            speed: 7.8,
            phaseOffset: 0.9,
            waveWeight: 0.62,
            harmonicWeight: 0.04 + (high * 0.22 + mid * 0.10),
            scale: 0.78
        )
        // Ribbon 1 (Hero): Primary voice waveform + fundamental presence
        let primaryRibbon = buildRibbon(
            freq: 3.5,
            speed: 6.2,
            phaseOffset: 0.0,
            waveWeight: 0.92,
            harmonicWeight: 0.04 + mid * 0.18,
            scale: 1.0
        )

        // Draw warm solar-amber counter-wave
        context.stroke(
            amberRibbon,
            with: .color(solarAmber.opacity(0.32 + energy * 0.34)),
            style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
        )

        // Draw electric-cyan harmonic echo
        context.stroke(
            cyanEchoRibbon,
            with: .color(deepCyan.opacity(0.36 + energy * 0.34)),
            style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)
        )

        // Wide outer electric-cyan phosphor bloom around the hero wave
        context.stroke(
            primaryRibbon,
            with: .color(electricCyan.opacity(0.20 + energy * 0.26)),
            style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round)
        )
        // Tight inner cyan-white halo
        context.stroke(
            primaryRibbon,
            with: .color(electricCyan.opacity(0.52 + energy * 0.32)),
            style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
        )
        // Razor-sharp incandescent white-cyan filament core
        context.stroke(
            primaryRibbon,
            with: .linearGradient(
                Gradient(colors: [
                    electricCyan.opacity(0.85),
                    hotWhite,
                    solarAmber.opacity(0.92),
                    hotWhite,
                    electricCyan.opacity(0.85)
                ]),
                startPoint: CGPoint(x: 6, y: midY),
                endPoint: CGPoint(x: size.width - 6, y: midY)
            ),
            style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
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
        let colWidth = 18.0
        let gap = 7.0
        let totalWidth = colWidth * 3 + gap * 2
        let originX = (size.width - totalWidth) * 0.5
        let crimson = Color(red: 1.0, green: 0.10, blue: 0.16)
        let rubyEdge = Color(red: 1.0, green: 0.28, blue: 0.30)
        let deepRuby = Color(red: 0.58, green: 0.02, blue: 0.08)

        let idleBreath = active && !processing ? (0.10 + (reduceMotion ? 0 : (sin(time * 3.2) + 1.0) * 0.04)) : 0.0

        for col in 0..<3 {
            let colHeight = size.height * (col == 1 ? 0.90 : 0.78)
            let topY = (size.height - colHeight) * 0.5
            let pitch = colHeight / Double(rows)
            let x = originX + Double(col) * (colWidth + gap)

            let rawStrength = max(bands[col], col == 1 ? idleBreath : 0)
            let strength = pow(min(1, max(0, rawStrength)), 0.92)
            let litPairs = (active || processing) ? Int((strength * Double(halfRows)).rounded()) : 0
            let peakPairs = active ? Int((pow(min(1, max(0, peaks[col])), 0.92) * Double(halfRows)).rounded()) : 0

            // Soft crimson ambient column backlight
            if litPairs > 0 {
                let glowHeight = max(26, Double(litPairs * 2) * pitch + 26)
                let glowRect = CGRect(
                    x: x - 10,
                    y: (size.height - glowHeight) * 0.5,
                    width: colWidth + 20,
                    height: glowHeight
                )
                context.fill(
                    Path(ellipseIn: glowRect),
                    with: .radialGradient(
                        Gradient(colors: [crimson.opacity(0.14 * strength), .clear]),
                        center: CGPoint(x: x + colWidth * 0.5, y: size.height * 0.5),
                        startRadius: 1,
                        endRadius: glowHeight * 0.55
                    )
                )
            }

            let centerRow = Double(rows - 1) * 0.5
            for row in 0..<rows {
                let distFromCenter = abs(Double(row) - centerRow)
                let pairIndex = Int(floor(distFromCenter)) + 1
                let isLit = pairIndex <= litPairs
                let isPeakCap = !isLit && peakPairs > 1 && pairIndex == peakPairs

                let segRect = CGRect(
                    x: x,
                    y: topY + Double(row) * pitch + 0.75,
                    width: colWidth,
                    height: max(1.5, pitch - 1.8)
                )
                let path = Path(roundedRect: segRect, cornerRadius: 1.1)

                if isLit {
                    // Translucent smoked-ruby glass segments (~24–40% opacity) with a subtle glowing rim
                    // so KITT's iconic 3-bar silhouette stays unmistakable while letting the wave shine in front!
                    var cell = context
                    cell.opacity = 0.24 + 0.17 * strength
                    cell.fill(
                        path,
                        with: .linearGradient(
                            Gradient(colors: [rubyEdge, crimson, deepRuby]),
                            startPoint: CGPoint(x: segRect.midX, y: segRect.minY),
                            endPoint: CGPoint(x: segRect.midX, y: segRect.maxY)
                        )
                    )
                    var rim = context
                    rim.opacity = 0.28 + 0.22 * strength
                    rim.stroke(path, with: .color(rubyEdge), lineWidth: 0.55)
                } else if isPeakCap {
                    // Subtle translucent ruby peak-hold pip
                    var cap = context
                    cap.opacity = 0.48
                    cap.fill(path, with: .color(rubyEdge))
                } else {
                    // Unlit dark ruby cell
                    context.fill(path, with: .color(crimson.opacity(0.045)))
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
