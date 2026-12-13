import Foundation
import AVFoundation
import Combine
import os.log

@MainActor
internal class AudioRecorder: NSObject, ObservableObject {
    @Published var isRecording = false {
        didSet {
            guard oldValue != isRecording, !AppEnvironment.isRunningTests else { return }
            // Chain state changes so even a very quick press/release arrives in
            // order. This also reserves dictation when live preview is disabled.
            let previous = recordingStateTask
            let active = isRecording
            recordingStateTask = Task {
                await previous?.value
                await MLDaemonManager.shared.setRecordingActive(active)
            }
        }
    }
    private var recordingStateTask: Task<Void, Never>?
    @Published var audioLevel: Float = 0.0
    @Published private(set) var audioLevelHistory = Array(repeating: Float(0), count: 48)
    @Published var hasPermission = false
    let meterState = AudioMeterState()
    let streamingPreview = StreamingPreviewCoordinator()

    private let usesUnifiedCapture: Bool
    private let unifiedCapture = UnifiedAudioCapture()
    private var isUnifiedCaptureActive = false
    private var audioRecorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var levelUpdateTimer: Timer?
    private let volumeManager: MicrophoneVolumeManager
    private let recorderFactory: (URL, [String: Any]) throws -> AVAudioRecorder
    private let dateProvider: () -> Date
    private(set) var currentSessionStart: Date?
    private(set) var lastRecordingDuration: TimeInterval?

    override init() {
        self.usesUnifiedCapture = !AppEnvironment.isRunningTests
        self.volumeManager = MicrophoneVolumeManager.shared
        self.recorderFactory = { url, settings in try AVAudioRecorder(url: url, settings: settings) }
        self.dateProvider = { Date() }
        super.init()
        setupRecorder()
        checkMicrophonePermission()
    }

    init(
        volumeManager: MicrophoneVolumeManager = .shared,
        recorderFactory: @escaping (URL, [String: Any]) throws -> AVAudioRecorder,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.usesUnifiedCapture = false
        self.volumeManager = volumeManager
        self.recorderFactory = recorderFactory
        self.dateProvider = dateProvider
        super.init()
        setupRecorder()
        checkMicrophonePermission()
    }
    
    private func setupRecorder() {
        // AVAudioSession is not needed on macOS
    }
    
    func checkMicrophonePermission() {
        let permissionStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        
        switch permissionStatus {
        case .authorized:
            self.hasPermission = true
        case .denied, .restricted:
            self.hasPermission = false
        case .notDetermined:
            // Never trigger a real system permission prompt in unit tests.
            guard !AppEnvironment.isRunningTests else {
                self.hasPermission = false
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    self?.hasPermission = granted
                }
            }
        @unknown default:
            self.hasPermission = false
        }
    }
    
    func requestMicrophonePermission() {
        // Never trigger a real system permission prompt in unit tests.
        guard !AppEnvironment.isRunningTests else {
            hasPermission = false
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor [weak self] in
                self?.hasPermission = granted
            }
        }
    }
    
    func startRecording() -> Bool {
        // Check permission first
        guard hasPermission else {
            return false
        }
        
        // Prevent re-entrancy - if already recording, return false
        guard audioRecorder == nil, !isUnifiedCaptureActive else {
            return false
        }

        // Boost microphone volume synchronously BEFORE starting AVAudioEngine so we never
        // mutate CoreAudio device properties 10 ms after engine.start() (which can trigger
        // an unnecessary AVAudioEngineConfigurationChange).
        if UserDefaults.standard.autoBoostMicrophoneVolume && !AppEnvironment.isRunningTests {
            volumeManager.boostMicrophoneVolumeSync()
        }

        let tempPath = FileManager.default.temporaryDirectory
        let timestamp = dateProvider().timeIntervalSince1970

        // Single-capture 16 kHz Float32 WAV path: feeds final transcription, live preview,
        // and the 3-band KITT spectral visualizer from one AVAudioEngine tap.
        if usesUnifiedCapture {
            let wavURL = tempPath.appendingPathComponent("recording_\(timestamp).wav")
            let streamingOn = AppDefaults.streamingEnabled()
            let previewID = streamingPreview.start(enabled: streamingOn, externalFeed: true)
            let previewCoordinator = streamingPreview
            let onPreviewPCM: (@Sendable (Data) -> Void)? = previewID.map { id in
                { @Sendable [weak previewCoordinator] data in
                    Task { @MainActor in previewCoordinator?.feedExternalPCM(data, sessionID: id) }
                }
            }
            let meter = meterState
            do {
                try unifiedCapture.start(
                    outputURL: wavURL,
                    onPreviewPCM: onPreviewPCM,
                    onMeter: { @Sendable [weak meter] snapshot in
                        Task { @MainActor in meter?.update(snapshot) }
                    },
                    onPreviewFailure: { @Sendable [weak previewCoordinator] in
                        guard let previewID else { return }
                        Task { @MainActor in
                            previewCoordinator?.failExternal(sessionID: previewID, reason: "Audio preview unavailable")
                        }
                    },
                    onCaptureFailure: { @Sendable [weak self] in
                        Task { @MainActor [weak self] in
                            self?.failoverFromUnifiedToAVAudioRecorder()
                        }
                    }
                )
                recordingURL = wavURL
                isUnifiedCaptureActive = true
                currentSessionStart = dateProvider()
                lastRecordingDuration = nil
                self.isRecording = true
                return true
            } catch {
                Logger.audioRecorder.warning("Unified capture unavailable, falling back to AVAudioRecorder: \(error.localizedDescription)")
                streamingPreview.stop()
                try? FileManager.default.removeItem(at: wavURL)
            }
        }

        let audioFilename = tempPath.appendingPathComponent("recording_\(timestamp).m4a")
        recordingURL = audioFilename
        
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        
        // Note: On macOS, microphone selection is handled at the system level
        // The AVAudioRecorder will use the system's default input device
        // Users can change this in System Preferences > Sound > Input
        
        do {
            audioRecorder = try recorderFactory(audioFilename, settings)
            audioRecorder?.delegate = self
            audioRecorder?.isMeteringEnabled = true
            guard audioRecorder?.record() == true else {
                throw CocoaError(.fileWriteUnknown)
            }
            currentSessionStart = dateProvider()
            lastRecordingDuration = nil
            
            self.isRecording = true
            self.startLevelMonitoring()
            streamingPreview.start(enabled: AppDefaults.streamingEnabled())
            return true
        } catch {
            Logger.audioRecorder.error("Failed to start recording: \(error.localizedDescription)")
            audioRecorder?.stop()
            audioRecorder = nil
            currentSessionStart = nil
            lastRecordingDuration = nil
            try? FileManager.default.removeItem(at: audioFilename)
            recordingURL = nil
            stopLevelMonitoring()
            // Restore volume if recording failed and we boosted it
            if UserDefaults.standard.autoBoostMicrophoneVolume {
                Task {
                    await volumeManager.restoreMicrophoneVolume()
                }
            }
            // Recheck permissions if recording failed
            checkMicrophonePermission()
            return false
        }
    }
    
    func stopRecording() -> URL? {
        let now = dateProvider()
        let sessionDuration = currentSessionStart.map { now.timeIntervalSince($0) }
        lastRecordingDuration = sessionDuration
        currentSessionStart = nil

        if isUnifiedCaptureActive {
            isUnifiedCaptureActive = false
            _ = unifiedCapture.stop(discardFile: false)
        } else {
            audioRecorder?.stop()
            audioRecorder = nil
        }
        streamingPreview.stop()

        // Restore microphone volume if it was boosted
        if UserDefaults.standard.autoBoostMicrophoneVolume {
            Task {
                await volumeManager.restoreMicrophoneVolume()
            }
        }

        // Update @Published properties on main thread
        self.isRecording = false
        self.stopLevelMonitoring()
        self.meterState.reset()

        return recordingURL
    }
    
    func cleanupRecording() {
        guard let url = recordingURL else { return }
        
        // Restore microphone volume if it was boosted (in case of cancellation/cleanup)
        if UserDefaults.standard.autoBoostMicrophoneVolume {
            Task {
                await volumeManager.restoreMicrophoneVolume()
            }
        }

        currentSessionStart = nil
        lastRecordingDuration = nil
        
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Logger.audioRecorder.error("Failed to cleanup recording file: \(error.localizedDescription)")
        }
        
        recordingURL = nil
    }
    
    func cancelRecording() {
        // Stop recording and cleanup without returning URL
        if isUnifiedCaptureActive {
            isUnifiedCaptureActive = false
            _ = unifiedCapture.stop(discardFile: true)
        } else {
            audioRecorder?.stop()
            audioRecorder = nil
        }
        streamingPreview.stop()
        currentSessionStart = nil
        lastRecordingDuration = nil

        // Restore microphone volume if it was boosted
        if UserDefaults.standard.autoBoostMicrophoneVolume {
            Task {
                await volumeManager.restoreMicrophoneVolume()
            }
        }

        // Update @Published properties on main thread
        self.isRecording = false
        self.stopLevelMonitoring()
        self.meterState.reset()

        // Clean up the recording file
        cleanupRecording()
    }
    
    private func startLevelMonitoring() {
        audioLevelHistory = Array(repeating: 0, count: 48)
        // Use a more efficient approach for macOS
        levelUpdateTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, let recorder = self.audioRecorder else { return }

                recorder.updateMeters()
                let normalizedLevel = self.normalizeLevel(recorder.averagePower(forChannel: 0))

                self.audioLevel = normalizedLevel
                self.audioLevelHistory.removeFirst()
                self.audioLevelHistory.append(normalizedLevel)
                self.meterState.updateScalarLevel(normalizedLevel)
            }
        }
    }
    
    private func stopLevelMonitoring() {
        levelUpdateTimer?.invalidate()
        levelUpdateTimer = nil
        audioLevel = 0.0
        audioLevelHistory = Array(repeating: 0, count: 48)
    }
    
    private func normalizeLevel(_ level: Float) -> Float {
        // Convert dB to linear scale (0.0 to 1.0)
        let minDb: Float = -60.0
        let maxDb: Float = 0.0
        
        let clampedLevel = max(minDb, min(maxDb, level))
        return (clampedLevel - minDb) / (maxDb - minDb)
    }

    /// Hot-swaps an in-progress session to AVAudioRecorder if AVAudioEngine fails all recovery retries
    /// during a hardware/Bluetooth route change, so the user's speech is still captured.
    private func failoverFromUnifiedToAVAudioRecorder() {
        guard isRecording, isUnifiedCaptureActive else { return }
        Logger.audioRecorder.warning("Hot-swapping active session from AVAudioEngine to AVAudioRecorder fallback")
        isUnifiedCaptureActive = false
        _ = unifiedCapture.stop(discardFile: true)
        streamingPreview.stop()

        let tempPath = FileManager.default.temporaryDirectory
        let timestamp = dateProvider().timeIntervalSince1970
        let fallbackURL = tempPath.appendingPathComponent("recording_\(timestamp).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        do {
            let fallbackRecorder = try recorderFactory(fallbackURL, settings)
            fallbackRecorder.delegate = self
            fallbackRecorder.isMeteringEnabled = true
            if fallbackRecorder.record() {
                audioRecorder = fallbackRecorder
                recordingURL = fallbackURL
                startLevelMonitoring()
            }
        } catch {
            Logger.audioRecorder.error("Failover AVAudioRecorder could not start: \(error.localizedDescription)")
        }
    }
}

extension AudioRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag {
            Logger.audioRecorder.error("Recording finished unsuccessfully")
        }
    }
}
