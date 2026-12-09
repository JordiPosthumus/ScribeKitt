import Foundation
import os.log
import AudioToolbox

internal enum ParakeetError: Error, LocalizedError, Equatable {
    case pythonNotFound(path: String)
    case scriptNotFound
    case transcriptionFailed(String)
    case invalidResponse(String)
    case dependencyMissing(String, installCommand: String)
    case processTimedOut(TimeInterval)
    case modelNotReady
    
    var errorDescription: String? {
        switch self {
        case .pythonNotFound(let path):
            return "Python runtime not available at: \(path)\n\nFix:\n• Open the existing local Python runtime"
        case .scriptNotFound:
            return "Parakeet transcription script not found in app bundle"
        case .transcriptionFailed(let message):
            return "Parakeet transcription failed: \(message)"
        case .invalidResponse(let message):
            return "Invalid response from Parakeet: \(message)"
        case .dependencyMissing(let dependency, _):
            return "\(dependency) is not installed\n\nFix: Open the existing local Python runtime"
        case .processTimedOut(let timeout):
            return "Transcription timed out after \(timeout) seconds\n\nTry with a shorter audio file or check system resources"
        case .modelNotReady:
            return "The selected speech model isn’t ready. Choose a different model in Settings, or prepare the model files and try again."
        }
    }
}

internal struct ParakeetResponse: Codable {
    let text: String
    let success: Bool
    let error: String?
}

internal class ParakeetService {
    private let logger = Logger(subsystem: "com.audiowhisper.app", category: "ParakeetService")
    private let daemon = MLDaemonManager.shared
    private let cacheRoot: URL
    private let defaults: UserDefaults

    init(
        cacheRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub"),
        defaults: UserDefaults = .standard
    ) {
        self.cacheRoot = cacheRoot
        self.defaults = defaults
    }

    internal var selectedModel: ParakeetModel {
        ParakeetModel.selected(in: defaults)
    }

    func transcribe(audioFileURL: URL, pythonPath _: String? = nil) async throws -> String {
        // Step 0: Do not download here; just verify the selected model exists.
        guard isModelCached() else {
            throw ParakeetError.modelNotReady
        }

        // Fast path: recordings from UnifiedAudioCapture are already 16 kHz mono Float32 WAV,
        // which Python's parakeet.py reads directly from its data chunk with zero transcoding.
        if Float32WAVWriter.isDirectParakeetWAV(url: audioFileURL) {
            return try await transcribeWithRawPCM(pcmDataURL: audioFileURL)
        }

        // Step 1: Process external or legacy audio with Swift AudioProcessor to create raw PCM data
        let pcmDataURL = try await processAudioToRawPCM(audioFileURL: audioFileURL)
        defer {
            // Clean up the temporary PCM file
            try? FileManager.default.removeItem(at: pcmDataURL)
        }
        
        // Step 2: Call Python with the raw PCM data instead of original audio
        return try await transcribeWithRawPCM(pcmDataURL: pcmDataURL)
    }

    private var selectedRepo: String {
        let model = selectedModel
        return model.isBark ? ModelPaths.directory(for: model, defaults: defaults).path : model.rawValue
    }

    internal func isModelCached() -> Bool {
        isModelCached(for: selectedModel)
    }

    internal func isModelCached(for model: ParakeetModel) -> Bool {
        if model.isBark {
            return ModelPaths.isPrepared(model, defaults: defaults)
        }

        let escaped = model.rawValue.replacingOccurrences(of: "/", with: "--")
        let base = cacheRoot.appendingPathComponent("models--\(escaped)")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue else { return false }
        let refsMain = base.appendingPathComponent("refs/main")
        guard let rev = try? String(contentsOf: refsMain, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !rev.isEmpty else {
            return false
        }
        let snap = base.appendingPathComponent("snapshots/\(rev)")
        guard FileManager.default.fileExists(atPath: snap.path, isDirectory: &isDir), isDir.boolValue else { return false }
        // Both files are needed by from_pretrained. A directory or dangling
        // weight symlink left by an interrupted setup is not a ready model.
        return ["config.json", "model.safetensors"].allSatisfy { name in
            let url = snap.appendingPathComponent(name).resolvingSymlinksInPath()
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
            return size > 0 && FileManager.default.isReadableFile(atPath: url.path)
        }
    }
    
    internal func processAudioToRawPCM(audioFileURL: URL) async throws -> URL {
        // Create temporary file for raw PCM data
        let tempPCMURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio_pcm_\(UUID().uuidString).raw")
        
        do {
            try writeAudioPCM(url: audioFileURL, to: tempPCMURL, samplingRate: 16000)

            return tempPCMURL
            
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ParakeetError.transcriptionFailed("Audio processing failed: \(error.localizedDescription)")
        }
    }
    
    private func transcribeWithRawPCM(pcmDataURL: URL) async throws -> String {
        do {
            // Resolve once so the final pass cannot switch models mid-request.
            let repo = selectedRepo
            let text = try await daemon.transcribe(repo: repo, pcmPath: pcmDataURL.path)
            logger.info("Parakeet transcription successful")
            return text
        } catch {
            logger.error("Parakeet transcription error: \(error.localizedDescription)")
            throw error
        }
    }
    
    func validateSetup(pythonPath _: String? = nil) async throws {
        guard isModelCached() else {
            throw ParakeetError.modelNotReady
        }

        do {
            try await daemon.warmup(type: "parakeet", repo: selectedRepo)
        } catch {
            logger.error("Parakeet warmup failed: \(error.localizedDescription)")
            throw ParakeetError.transcriptionFailed("Parakeet daemon unavailable: \(error.localizedDescription)")
        }
    }
}
