import Foundation
import XCTest
@testable import AudioWhisper

@MainActor
final class CustomDictionaryTests: XCTestCase {
    func testWordBoundaryAndPunctuationAwareReplacement() {
        let engine = CustomDictionaryEngine(entries: [
            DictionaryEntry(replacement: "ScribeKitt", aliases: ["Scribe Kit", "ScribeKit", "Scribe Kid"]),
            DictionaryEntry(replacement: "KITT", aliases: ["kit"])
        ])

        let result = engine.apply(to: "I love Scribe Kit, Scribe Kit's UI, scribe-kit, and my kit in the kitchen.")
        XCTAssertEqual(result.text, "I love ScribeKitt, ScribeKitt's UI, ScribeKitt, and my KITT in the kitchen.")
        XCTAssertEqual(result.appliedCount, 4)
    }

    func testLongestMatchWinsWithoutCascading() {
        let engine = CustomDictionaryEngine(entries: [
            DictionaryEntry(replacement: "ScribeKitt", aliases: ["Scribe Kit"]),
            DictionaryEntry(replacement: "KITT", aliases: ["Kit"])
        ])

        let result = engine.apply(to: "Scribe Kit works great.")
        XCTAssertEqual(result.text, "ScribeKitt works great.")
        XCTAssertEqual(result.appliedCount, 1)
    }

    func testCaseSensitiveRuleRespected() {
        let engine = CustomDictionaryEngine(entries: [
            DictionaryEntry(replacement: "Cloudflare Workers", aliases: ["CFW"], caseSensitive: true)
        ])

        XCTAssertEqual(engine.apply(to: "Deploy to CFW now").text, "Deploy to Cloudflare Workers now")
        XCTAssertEqual(engine.apply(to: "Deploy to cfw now").text, "Deploy to cfw now")
    }

    func testDisabledEntriesAreIgnored() {
        let engine = CustomDictionaryEngine(entries: [
            DictionaryEntry(replacement: "ScribeKitt", aliases: ["Scribe Kit"], isEnabled: false)
        ])

        let result = engine.apply(to: "Using Scribe Kit")
        XCTAssertEqual(result.text, "Using Scribe Kit")
        XCTAssertEqual(result.appliedCount, 0)
    }

    func testEditDetectorSuggestsConciseCorrectionsAndSkipsRewrites() {
        let suggestion = DictionaryEditDetector.suggest(
            original: "Hey I am testing Scribe Kit right now.",
            edited: "Hey I am testing ScribeKitt right now."
        )
        XCTAssertEqual(suggestion, DictionarySuggestion(heardAs: "Scribe Kit", replaceWith: "ScribeKitt"))

        let capFix = DictionaryEditDetector.suggest(
            original: "Deploy on cloudflare today.",
            edited: "Deploy on Cloudflare today."
        )
        XCTAssertEqual(capFix, DictionarySuggestion(heardAs: "cloudflare", replaceWith: "Cloudflare"))

        // Already covered rule should not re-suggest
        let existing = [DictionaryEntry(replacement: "ScribeKitt", aliases: ["Scribe Kit"])]
        XCTAssertNil(DictionaryEditDetector.suggest(
            original: "Testing Scribe Kit.",
            edited: "Testing ScribeKitt.",
            existingEntries: existing
        ))

        // Large paragraph rewrite should not generate a noisy suggestion
        XCTAssertNil(DictionaryEditDetector.suggest(
            original: "One two three four five six seven.",
            edited: "Alpha beta gamma delta epsilon zeta eta."
        ))
    }

    func testStorePersistenceAliasMergeAndJSONRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictionaryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("dictionary.json")
        let store = CustomDictionaryStore(fileURL: fileURL, seedDefaults: false)
        store.addRule(heardAs: "Scribe Kit, Scribe Kid", replaceWith: "ScribeKitt")
        store.addRule(heardAs: "ScribeKit", replaceWith: "ScribeKitt")

        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries[0].aliases, ["Scribe Kit", "Scribe Kid", "ScribeKit"])
        XCTAssertEqual(store.apply(to: "Hello Scribe Kid").text, "Hello ScribeKitt")

        // Reload from disk
        let reloaded = CustomDictionaryStore(fileURL: fileURL, seedDefaults: false)
        XCTAssertEqual(reloaded.entries.count, 1)
        XCTAssertEqual(reloaded.apply(to: "Using ScribeKit").text, "Using ScribeKitt")

        // Export / import into a fresh store
        let exported = try reloaded.exportJSON()
        let secondURL = tempDir.appendingPathComponent("dictionary2.json")
        let importedStore = CustomDictionaryStore(fileURL: secondURL, seedDefaults: false)
        let count = try importedStore.importJSON(exported)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(importedStore.apply(to: "Try Scribe Kit").text, "Try ScribeKitt")
    }

    func testWordSafeBoundaryNeverSplitsMidWord() {
        let text = "familiar voice display. The transcript grows"
        // Offset 17 lands between "di" and "splay."
        let proposed = "familiar voice di".count
        let safe = FloatingRecorderView.wordSafeBoundary(in: text, proposedOffset: proposed)
        let idx = text.index(text.startIndex, offsetBy: safe)
        XCTAssertEqual(String(text[..<idx]), "familiar voice ")
        XCTAssertEqual(String(text[idx...]), "display. The transcript grows")
    }
}
