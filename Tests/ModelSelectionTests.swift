import XCTest
@testable import AudioWhisper

final class ModelSelectionTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "ScribeKitt.ModelSelectionTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testBarkModelsAreOptionalAlternativesToParakeet() {
        XCTAssertEqual(ParakeetModel.allCases.first, .v2English)
        XCTAssertFalse(ParakeetModel.v2English.isBark)
        XCTAssertTrue(ParakeetModel.bark30Clean.isBark)
        XCTAssertTrue(ParakeetModel.bark30.isBark)
        XCTAssertTrue(ParakeetModel.bark30Plus.isBark)
        XCTAssertTrue(ParakeetModel.bark30Pro.isBark)
        XCTAssertEqual(ParakeetModel.v2English.repoPath, ParakeetModel.v2English.rawValue)
        XCTAssertEqual(ParakeetModel.bark30Clean.displayName, "Bark 3.0 Clean")
    }

    func testSelectionFallsBackToTheDefaultForUnknownStoredValues() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertEqual(ParakeetModel.selected(in: defaults), .v2English)

        defaults.set("retired-model", forKey: AppDefaults.Keys.selectedParakeetModel)
        XCTAssertEqual(ParakeetModel.selected(in: defaults), .v2English)

        defaults.set(ParakeetModel.bark30Plus.rawValue, forKey: AppDefaults.Keys.selectedParakeetModel)
        XCTAssertEqual(ParakeetModel.selected(in: defaults), .bark30Plus)
    }

    func testBarkModelFolderComesFromTheConfiguredRoot() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScribeKittModels-\(UUID().uuidString)", isDirectory: true)
        defaults.set(root.path, forKey: ModelPaths.rootOverrideKey)

        XCTAssertEqual(
            ParakeetModel.bark30Clean.repoPath(in: defaults),
            root.appendingPathComponent(ParakeetModel.bark30Clean.rawValue, isDirectory: true).path
        )
        XCTAssertEqual(ParakeetModel.v2English.repoPath(in: defaults), ParakeetModel.v2English.rawValue)
    }

    func testBarkReadinessRequiresBothFilesToBeNonEmpty() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScribeKittModels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let model = ParakeetModel.bark30Clean
        let directory = root.appendingPathComponent(model.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        XCTAssertFalse(ModelPaths.isPrepared(model, root: root))

        try Data("{}".utf8).write(to: directory.appendingPathComponent("config.json"))
        XCTAssertFalse(ModelPaths.isPrepared(model, root: root))

        try Data().write(to: directory.appendingPathComponent("model.safetensors"))
        XCTAssertFalse(ModelPaths.isPrepared(model, root: root), "An empty weight file must not count as ready")

        try Data(repeating: 0, count: 32).write(to: directory.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(ModelPaths.isPrepared(model, root: root))
        XCTAssertFalse(ModelPaths.isPrepared(.v2English, root: root))
    }

    func testServiceReadinessUsesTheSelectedModel() async throws {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        let modelsRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScribeKittModels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelsRoot) }
        defaults.set(modelsRoot.path, forKey: ModelPaths.rootOverrideKey)

        let service = ParakeetService(
            cacheRoot: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true),
            defaults: defaults
        )
        XCTAssertFalse(service.isModelCached())

        defaults.set(ParakeetModel.bark30Pro.rawValue, forKey: AppDefaults.Keys.selectedParakeetModel)
        XCTAssertEqual(service.selectedModel, .bark30Pro)
        XCTAssertFalse(service.isModelCached())

        let directory = modelsRoot.appendingPathComponent(ParakeetModel.bark30Pro.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("config.json"))
        try Data(repeating: 0, count: 32).write(to: directory.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(service.isModelCached())
    }
}
