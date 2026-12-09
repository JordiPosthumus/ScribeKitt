import CryptoKit
import Foundation

internal enum UvError: Error, LocalizedError {
    case uvNotFound
    case uvTooOld(found: String, required: String)
    case pythonNotUsable(String)
    case venvCreationFailed(String)
    case syncFailed(String)

    var errorDescription: String? {
        switch self {
        case .uvNotFound:
            return "uv not found. Install with: brew install uv — or bundle an arm64 uv at Sources/Resources/bin/uv."
        case let .uvTooOld(found, required):
            return "uv version \(found) is too old; require \(required)+"
        case .pythonNotUsable(let msg):
            return "Python not usable: \(msg)"
        case .venvCreationFailed(let msg):
            return "Failed to create venv: \(msg)"
        case .syncFailed(let msg):
            return "Failed to sync Python deps: \(msg)"
        }
    }
}

internal struct UvBootstrap {
    static let minUvVersion = "0.8.5"
    static let defaultPythonVersion = "3.11"

    // Where we keep the app-managed project (contains pyproject + .venv)
    static func projectDir() throws -> URL {
        let fm = FileManager.default
        let appSupportBase = try applicationSupportBaseDirectory()
        let appSupport = appSupportBase.appendingPathComponent("AudioWhisper", isDirectory: true)
        if !fm.fileExists(atPath: appSupport.path) {
            try fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        }
        let proj = appSupport.appendingPathComponent("python_project", isDirectory: true)
        if !fm.fileExists(atPath: proj.path) {
            try fm.createDirectory(at: proj, withIntermediateDirectories: true)
        }
        return proj
    }

    // Find uv or throw precise error (too old vs not found)
    static func findUv() throws -> URL {
        var foundButOld: (URL, String)? = nil
        // PATH
        if let pathUv = which("uv") {
            let url = URL(fileURLWithPath: pathUv)
            if let ver = try? uvVersion(at: url) {
                if isVersion(ver, greaterOrEqualThan: minUvVersion) { return url }
                foundButOld = (url, ver)
            }
        }
        // Bundled at bin/uv
        if let resURL = Bundle.main.resourceURL {
            let url = resURL.appendingPathComponent("bin/uv")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                if let ver = try? uvVersion(at: url) {
                    if isVersion(ver, greaterOrEqualThan: minUvVersion) { return url }
                    foundButOld = foundButOld ?? (url, ver)
                }
            }
        }
        // Per-user tools dir
        if let toolsURL = try? applicationSupportBaseDirectory()
            .appendingPathComponent("AudioWhisper/bin", isDirectory: true) {
            let url = toolsURL.appendingPathComponent("uv")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                if let ver = try? uvVersion(at: url) {
                    if isVersion(ver, greaterOrEqualThan: minUvVersion) { return url }
                    foundButOld = foundButOld ?? (url, ver)
                }
            }
        }
        if let (_, ver) = foundButOld { throw UvError.uvTooOld(found: ver, required: minUvVersion) }
        throw UvError.uvNotFound
    }

    private static let syncStampFilename = ".pyproject.sha256"

    /// Fast-path resolver for normal daemon startup: reuses an already-synced `.venv`
    /// without invoking `which uv`, `uv --version`, or `uv sync` when `pyproject.toml`
    /// has not changed since the last successful sync.
    static func resolvePythonFast(userPython: String? = nil, log: ((String)->Void)? = nil) throws -> URL {
        if let proj = try? projectDir(),
           let existingPython = existingVenvPython(in: proj),
           isVenvUpToDate(in: proj) {
            return existingPython
        }
        return try ensureVenv(userPython: userPython, log: log)
    }

    // Ensure project exists and dependencies are synced with uv. Returns path to project .venv python.
    // If userPython is nil, we let uv provision or use its managed interpreter (via --python 3.x)
    static func ensureVenv(userPython: String? = nil, log: ((String)->Void)? = nil) throws -> URL {
        let uv = try findUv()
        let proj = try projectDir()

        let fm = FileManager.default
        // Copy pyproject.toml and uv.lock from bundle to project dir (if present / newer)
        try copyProjectFilesIfNeeded(to: proj)

        // Ensure .venv exists using specified Python (or default)
        let venvDir = proj.appendingPathComponent(".venv", isDirectory: true)
        if !fm.fileExists(atPath: venvDir.path) {
            let pythonSpecifier: String = (userPython?.isEmpty == false) ? userPython! : defaultPythonVersion
            log?("Creating project .venv with Python \(pythonSpecifier)…")
            let (out, err, status) = runInDir(uv.path, ["venv", "--python", pythonSpecifier], cwd: proj)
            if status != 0 { throw UvError.venvCreationFailed(err.isEmpty ? out : err) }
        }

        // Run uv sync in project directory. Try --offline first when a venv already
        // exists so routine upgrades finish in milliseconds without hitting PyPI.
        log?("Syncing project dependencies via uv sync…")
        var (out, err, status) = runInDir(uv.path, ["sync", "--offline"], cwd: proj)
        if status != 0 {
            (out, err, status) = runInDir(uv.path, ["sync"], cwd: proj)
        }
        if status != 0 { throw UvError.syncFailed(err.isEmpty ? out : err) }

        writeSyncStamp(in: proj)

        // Return the project venv python
        if let python = existingVenvPython(in: proj) {
            return python
        }
        throw UvError.pythonNotUsable("project venv python not found")
    }

    private static func existingVenvPython(in proj: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            proj.appendingPathComponent(".venv/bin/python3").path,
            proj.appendingPathComponent(".venv/bin/python").path
        ]
        for c in candidates where fm.isExecutableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        return nil
    }

    private static func bundledPyprojectURL() -> URL? {
        guard let res = Bundle.main.resourceURL else { return nil }
        let fm = FileManager.default
        let candidates = [
            res.appendingPathComponent("pyproject.toml"),
            res.appendingPathComponent("Resources/pyproject.toml")
        ]
        return candidates.first(where: { fm.fileExists(atPath: $0.path) })
    }

    private static func sha256Hex(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func isVenvUpToDate(in proj: URL) -> Bool {
        let stampURL = proj.appendingPathComponent(syncStampFilename)
        guard let savedHash = try? String(contentsOf: stampURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !savedHash.isEmpty else {
            return false
        }
        let referenceURL = bundledPyprojectURL() ?? proj.appendingPathComponent("pyproject.toml")
        guard let currentHash = sha256Hex(of: referenceURL) else {
            return false
        }
        return savedHash == currentHash
    }

    private static func writeSyncStamp(in proj: URL) {
        let referenceURL = bundledPyprojectURL() ?? proj.appendingPathComponent("pyproject.toml")
        guard let hash = sha256Hex(of: referenceURL) else { return }
        let stampURL = proj.appendingPathComponent(syncStampFilename)
        try? hash.write(to: stampURL, atomically: true, encoding: .utf8)
    }

    // Copy pyproject.toml and uv.lock from bundle to per-user project dir
    private static func copyProjectFilesIfNeeded(to proj: URL) throws {
        if let src = bundledPyprojectURL() {
            let dest = proj.appendingPathComponent("pyproject.toml")
            try copyIfDifferent(src: src, dst: dest)
        }
    }

    // MARK: - Utilities

    private static func which(_ cmd: String) -> String? {
        let (out, _, status) = run("/usr/bin/which", [cmd])
        guard status == 0 else { return nil }
        let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    // Allow tests to override the base Application Support directory via env var
    private static func applicationSupportBaseDirectory() throws -> URL {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["AUDIOWHISPER_APP_SUPPORT_DIR"], !override.isEmpty {
            let url = URL(fileURLWithPath: override, isDirectory: true)
            if !fm.fileExists(atPath: url.path) {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
            return url
        }
        return try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    private static func uvVersion(at url: URL) throws -> String {
        let (out, err, status) = run(url.path, ["--version"])
        guard status == 0 else { throw UvError.syncFailed(err.isEmpty ? out : err) }
        let s = out.trimmingCharacters(in: .whitespacesAndNewlines)
        // Common formats:
        //  - "uv 0.8.5 (ce3728681 2025-08-05)"
        //  - "uv 0.8.5"
        //  - "0.8.5"
        if let range = s.range(of: #"\d+\.\d+\.\d+([\-\+][A-Za-z0-9\.\-]+)?"#, options: .regularExpression) {
            return String(s[range])
        }
        let comps = s.split(separator: " ")
        if comps.count >= 2 && comps[0].lowercased() == "uv" { return String(comps[1]) }
        return s
    }

    private static func isVersion(_ v: String, greaterOrEqualThan min: String) -> Bool {
        func parse(_ s: String) -> [Int] { s.split(separator: ".").compactMap { Int($0) } }
        let a = parse(v)
        let b = parse(min)
        for i in 0..<max(a.count, b.count) {
            let ai = i < a.count ? a[i] : 0
            let bi = i < b.count ? b[i] : 0
            if ai != bi { return ai > bi }
        }
        return true
    }

    @discardableResult
    private static func run(_ cmd: String, _ args: [String]) -> (String, String, Int32) {
        ProcessOutput.run(cmd, args)
    }

    @discardableResult
    private static func runInDir(_ cmd: String, _ args: [String], cwd: URL) -> (String, String, Int32) {
        ProcessOutput.run(cmd, args, directory: cwd)
    }

    private static func copyIfDifferent(src: URL, dst: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            if let sData = try? Data(contentsOf: src),
               let dData = try? Data(contentsOf: dst),
               sData == dData {
                return
            }
            try fm.removeItem(at: dst)
        }
        try fm.copyItem(at: src, to: dst)
    }
}
