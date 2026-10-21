import Foundation

/// Resolves where optional, locally prepared Bark models live.
///
/// Normal installs keep models beside the app's existing data under
/// `~/Library/Application Support/AudioWhisper/models`. The
/// `ScribeKittModelRoot` user default is an explicit override used by
/// development/test builds so they can read a model folder without modifying
/// or depending on the installed app's application support directory.
internal enum ModelPaths {
    static let rootOverrideKey = "ScribeKittModelRoot"

    static func root(defaults: UserDefaults = .standard) -> URL {
        if let override = defaults.string(forKey: rootOverrideKey), !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }

        let fileManager = FileManager.default
        let support = (try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return support.appendingPathComponent("AudioWhisper/models", isDirectory: true)
    }

    static func directory(for model: ParakeetModel, defaults: UserDefaults = .standard) -> URL {
        root(defaults: defaults).appendingPathComponent(model.rawValue, isDirectory: true)
    }

    static func isPrepared(_ model: ParakeetModel, defaults: UserDefaults = .standard) -> Bool {
        isPrepared(model, root: root(defaults: defaults))
    }

    /// A converted Bark folder is ready only when both files the loader needs
    /// are present, non-empty, and readable. This mirrors the interrupted-download
    /// defense used by the Parakeet cache check.
    static func isPrepared(_ model: ParakeetModel, root: URL) -> Bool {
        guard model.isBark else { return false }
        let directory = root.appendingPathComponent(model.rawValue, isDirectory: true)
        return ["config.json", "model.safetensors"].allSatisfy { name in
            let url = directory.appendingPathComponent(name)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
            return size > 0 && FileManager.default.isReadableFile(atPath: url.path)
        }
    }
}
