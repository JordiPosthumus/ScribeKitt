import Foundation

internal enum TranscriptionProvider: String, CaseIterable, Codable, Sendable {
    // Legacy values remain readable in existing history; new recordings use Parakeet only.
    case openai = "openai"
    case gemini = "gemini" 
    case local = "local"
    case parakeet = "parakeet"
    
    var displayName: String {
        switch self {
        case .openai:
            return "OpenAI Whisper (Cloud)"
        case .gemini:
            return "Google Gemini (Cloud)"
        case .local:
            return "Whisper (Local)"
        case .parakeet:
            return "Parakeet"
        }
    }
}

/// Locally available speech models.
///
/// Parakeet v2 remains the default. Bark models are optional, pre-converted
/// model folders; their raw values are also the folder names below
/// `ModelPaths.root()`. Legacy history keeps storing the raw value, so the
/// existing Parakeet repository id remains decodable.
internal enum ParakeetModel: String, Codable, Sendable, CaseIterable {
    case v2English = "mlx-community/parakeet-tdt-0.6b-v2"
    case bark30Clean = "bark-3.0-clean"
    case bark30 = "bark-3.0"
    case bark30Plus = "bark-3.0-plus"
    case bark30Pro = "bark-3.0-pro"

    var displayName: String {
        switch self {
        case .v2English:
            return "Parakeet v2"
        case .bark30Clean:
            return "Bark 3.0 Clean"
        case .bark30:
            return "Bark 3.0"
        case .bark30Plus:
            return "Bark 3.0 Plus"
        case .bark30Pro:
            return "Bark 3.0 Pro"
        }
    }

    var detail: String {
        switch self {
        case .v2English:
            return "Current default. English dictation with verbatim output."
        case .bark30Clean:
            return "Bark 3.0 Clean. Drops “um”, false starts, and filler words. English."
        case .bark30:
            return "Bark 3.0. Every word, in the smallest Bark file. English."
        case .bark30Plus:
            return "Bark 3.0 Plus. Every word, with fewer mistakes than Bark 3.0. English."
        case .bark30Pro:
            return "Bark 3.0 Pro. Full precision; the most accurate Bark. English."
        }
    }

    var isBark: Bool { self != .v2English }

    /// The value passed to the Python daemon: an HF repository id for Parakeet
    /// v2, or an absolute converted-model folder for Bark.
    var repoId: String { rawValue }

    var repoPath: String {
        repoPath(in: .standard)
    }

    func repoPath(in defaults: UserDefaults) -> String {
        isBark ? ModelPaths.directory(for: self, defaults: defaults).path : rawValue
    }

    static func selected(in defaults: UserDefaults = .standard) -> ParakeetModel {
        guard let raw = defaults.string(forKey: AppDefaults.Keys.selectedParakeetModel),
              let model = ParakeetModel(rawValue: raw) else {
            return AppDefaults.defaultParakeetModel
        }
        return model
    }

    static func displayName(forStoredValue value: String) -> String {
        ParakeetModel(rawValue: value)?.displayName ?? value
    }
}
