import Combine
import Foundation
import os.log

internal struct DictionaryEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var replacement: String
    var aliases: [String]
    var caseSensitive: Bool
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        replacement: String,
        aliases: [String],
        caseSensitive: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.replacement = replacement
        self.aliases = aliases
        self.caseSensitive = caseSensitive
        self.isEnabled = isEnabled
    }
}

internal struct DictionaryApplicationResult: Equatable, Sendable {
    let text: String
    let appliedCount: Int
    let matchedReplacements: [String]
}

internal struct DictionarySuggestion: Equatable, Sendable {
    let heardAs: String
    let replaceWith: String
}

/// Pure, single-pass, word-boundary-aware replacement engine.
/// Matches longest aliases first in a single regex sweep so replacements never cascade into each other.
internal struct CustomDictionaryEngine {
    private struct CompiledRule {
        let alias: String
        let normalizedKey: String
        let replacement: String
        let caseSensitive: Bool
    }

    private let regex: NSRegularExpression?
    private let rules: [CompiledRule]

    init(entries: [DictionaryEntry]) {
        var expanded: [CompiledRule] = []
        for entry in entries where entry.isEnabled {
            let target = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { continue }
            for rawAlias in entry.aliases {
                let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !alias.isEmpty else { continue }
                let key = Self.canonicalWhitespace(alias)
                expanded.append(CompiledRule(
                    alias: alias,
                    normalizedKey: entry.caseSensitive ? key : key.lowercased(),
                    replacement: target,
                    caseSensitive: entry.caseSensitive
                ))
            }
        }

        // Longest phrases first; on tie, case-sensitive rules win before case-insensitive ones.
        expanded.sort { lhs, rhs in
            if lhs.alias.count != rhs.alias.count {
                return lhs.alias.count > rhs.alias.count
            }
            if lhs.caseSensitive != rhs.caseSensitive {
                return lhs.caseSensitive && !rhs.caseSensitive
            }
            return lhs.alias < rhs.alias
        }

        self.rules = expanded
        guard !expanded.isEmpty else {
            self.regex = nil
            return
        }

        let branches = expanded.map { Self.pattern(for: $0) }
        let combined = branches.joined(separator: "|")
        self.regex = try? NSRegularExpression(pattern: combined, options: [])
    }

    func apply(to text: String) -> DictionaryApplicationResult {
        guard !text.isEmpty, let regex else {
            return DictionaryApplicationResult(text: text, appliedCount: 0, matchedReplacements: [])
        }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else {
            return DictionaryApplicationResult(text: text, appliedCount: 0, matchedReplacements: [])
        }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0
        var appliedCount = 0
        var matchedReplacements: [String] = []

        for match in matches {
            let range = match.range
            guard range.location >= cursor else { continue }
            if range.location > cursor {
                output.append(nsText.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            }
            let matchedSlice = nsText.substring(with: range)
            if let replacement = resolveReplacement(for: matchedSlice) {
                output.append(replacement)
                if replacement != matchedSlice {
                    appliedCount += 1
                    matchedReplacements.append(replacement)
                }
            } else {
                output.append(matchedSlice)
            }
            cursor = range.location + range.length
        }

        if cursor < nsText.length {
            output.append(nsText.substring(from: cursor))
        }

        return DictionaryApplicationResult(
            text: output,
            appliedCount: appliedCount,
            matchedReplacements: matchedReplacements
        )
    }

    private func resolveReplacement(for matchedSlice: String) -> String? {
        let canonical = Self.canonicalWhitespace(matchedSlice)
        let lowered = canonical.lowercased()
        // Check exact case-sensitive rules first (matching regex branch precedence),
        // then case-insensitive rules.
        for rule in rules {
            if rule.caseSensitive {
                if canonical == rule.normalizedKey {
                    return rule.replacement
                }
            } else if lowered == rule.normalizedKey {
                return rule.replacement
            }
        }
        return nil
    }

    private static func canonicalWhitespace(_ value: String) -> String {
        let parts = value.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
        return parts.joined(separator: " ")
    }

    private static func pattern(for rule: CompiledRule) -> String {
        // Treat spaces/hyphens inside multi-word aliases flexibly so "scribe-kit" and "scribe kit" both match.
        let tokens = rule.alias.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
        let escapedBody = tokens
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "[\\s-]+")
        let startsWord = rule.alias.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
        let endsWord = rule.alias.last.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
        let prefix = startsWord ? "(?<![\\p{L}\\p{N}_])" : ""
        let suffix = endsWord ? "(?![\\p{L}\\p{N}_])" : ""
        let flag = rule.caseSensitive ? "(?-i:" : "(?i:"
        return "\(flag)\(prefix)\(escapedBody)\(suffix))"
    }
}

/// Detects a concise word/phrase correction from an inline edit so ScribeKitt can offer
/// a one-click "Always replace X -> Y" suggestion.
internal enum DictionaryEditDetector {
    static func suggest(original: String, edited: String, existingEntries: [DictionaryEntry] = []) -> DictionarySuggestion? {
        let oldTokens = tokenize(original)
        let newTokens = tokenize(edited)
        guard !oldTokens.isEmpty, !newTokens.isEmpty else { return nil }

        var prefix = 0
        while prefix < oldTokens.count && prefix < newTokens.count && oldTokens[prefix] == newTokens[prefix] {
            prefix += 1
        }
        if prefix == oldTokens.count && prefix == newTokens.count {
            return nil
        }

        var oldEnd = oldTokens.count
        var newEnd = newTokens.count
        while oldEnd > prefix && newEnd > prefix && oldTokens[oldEnd - 1] == newTokens[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }

        let removed = Array(oldTokens[prefix..<oldEnd])
        let inserted = Array(newTokens[prefix..<newEnd])
        guard !removed.isEmpty, !inserted.isEmpty,
              removed.count <= 4, inserted.count <= 4 else {
            return nil
        }

        let heardAs = stripEdgePunctuation(removed.joined(separator: " "))
        let replaceWith = stripEdgePunctuation(inserted.joined(separator: " "))
        guard !heardAs.isEmpty, !replaceWith.isEmpty, heardAs != replaceWith else {
            return nil
        }

        // Don't suggest a rule that is already covered by an enabled entry.
        let loweredHeard = heardAs.lowercased()
        let alreadyExists = existingEntries.contains { entry in
            entry.isEnabled
                && entry.replacement == replaceWith
                && entry.aliases.contains(where: { $0.lowercased() == loweredHeard })
        }
        guard !alreadyExists else { return nil }

        return DictionarySuggestion(heardAs: heardAs, replaceWith: replaceWith)
    }

    private static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func stripEdgePunctuation(_ value: String) -> String {
        let trimSet = CharacterSet(charactersIn: ".,!?;:\"'“”‘’()[]{}<>")
        return value.trimmingCharacters(in: trimSet).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
internal final class CustomDictionaryStore: ObservableObject {
    static let shared = CustomDictionaryStore()

    @Published private(set) var entries: [DictionaryEntry] = []

    private let fileURL: URL
    private let logger = Logger(subsystem: "com.audiowhisper.app", category: "CustomDictionary")
    private var engine: CustomDictionaryEngine

    static let defaultStarterEntries: [DictionaryEntry] = [
        DictionaryEntry(
            replacement: "ScribeKitt",
            aliases: ["Scribe Kit", "ScribeKit", "Scribe Kid"],
            caseSensitive: false,
            isEnabled: true
        )
    ]

    init(fileURL: URL? = nil, seedDefaults: Bool = true) {
        self.fileURL = fileURL ?? Self.defaultStoreURL()
        self.engine = CustomDictionaryEngine(entries: [])
        load(seedDefaults: seedDefaults)
    }

    static func defaultStoreURL() -> URL {
        let fm = FileManager.default
        if let override = UserDefaults.standard.string(forKey: "ScribeKittSupportRoot"), !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).appendingPathComponent("dictionary.json")
        }
        if let envOverride = ProcessInfo.processInfo.environment["AUDIOWHISPER_APP_SUPPORT_DIR"], !envOverride.isEmpty {
            return URL(fileURLWithPath: envOverride, isDirectory: true)
                .appendingPathComponent("AudioWhisper/dictionary.json")
        }
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("AudioWhisper/dictionary.json")
    }

    func apply(to text: String) -> DictionaryApplicationResult {
        engine.apply(to: text)
    }

    func addRule(heardAs rawHeard: String, replaceWith rawReplace: String, caseSensitive: Bool = false) {
        let replace = rawReplace.trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingAliases = rawHeard
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !replace.isEmpty, !incomingAliases.isEmpty else { return }

        if let index = entries.firstIndex(where: {
            $0.replacement == replace && $0.caseSensitive == caseSensitive
        }) {
            var updated = entries[index]
            for alias in incomingAliases {
                let exists = updated.aliases.contains {
                    caseSensitive ? $0 == alias : $0.caseInsensitiveCompare(alias) == .orderedSame
                }
                if !exists {
                    updated.aliases.append(alias)
                }
            }
            updated.isEnabled = true
            entries[index] = updated
        } else {
            entries.insert(
                DictionaryEntry(
                    replacement: replace,
                    aliases: incomingAliases,
                    caseSensitive: caseSensitive,
                    isEnabled: true
                ),
                at: 0
            )
        }
        rebuildAndPersist()
    }

    func update(_ entry: DictionaryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let cleanedReplacement = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedAliases = entry.aliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedReplacement.isEmpty, !cleanedAliases.isEmpty else { return }
        var normalized = entry
        normalized.replacement = cleanedReplacement
        normalized.aliases = cleanedAliases
        entries[index] = normalized
        rebuildAndPersist()
    }

    func toggleEnabled(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].isEnabled.toggle()
        rebuildAndPersist()
    }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        entries.removeAll { ids.contains($0.id) }
        rebuildAndPersist()
    }

    func remove(id: UUID) {
        remove(ids: [id])
    }

    func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(entries)
    }

    func importJSON(_ data: Data) throws -> Int {
        let decoded = try JSONDecoder().decode([DictionaryEntry].self, from: data)
        var importedCount = 0
        for item in decoded {
            let joined = item.aliases.joined(separator: ", ")
            guard !joined.isEmpty, !item.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            addRule(heardAs: joined, replaceWith: item.replacement, caseSensitive: item.caseSensitive)
            importedCount += 1
        }
        return importedCount
    }

    private func load(seedDefaults: Bool) {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                entries = try JSONDecoder().decode([DictionaryEntry].self, from: data)
                engine = CustomDictionaryEngine(entries: entries)
                return
            } catch {
                logger.error("Failed to read dictionary.json: \(error.localizedDescription)")
            }
        }
        if seedDefaults && !AppEnvironment.isRunningTests {
            entries = Self.defaultStarterEntries
            rebuildAndPersist()
        } else {
            entries = []
            engine = CustomDictionaryEngine(entries: [])
        }
    }

    private func rebuildAndPersist() {
        engine = CustomDictionaryEngine(entries: entries)
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try exportJSON()
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to persist dictionary.json: \(error.localizedDescription)")
        }
    }
}
