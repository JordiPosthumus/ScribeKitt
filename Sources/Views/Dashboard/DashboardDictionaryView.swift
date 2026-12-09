import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
internal struct DashboardDictionaryView: View {
    @ObservedObject var store: CustomDictionaryStore

    @State private var heardAsInput = ""
    @State private var replaceWithInput = ""
    @State private var caseSensitiveInput = false
    @State private var searchText = ""
    @State private var editingEntry: DictionaryEntry?
    @State private var statusBanner: String?

    init(store: CustomDictionaryStore? = nil) {
        self.store = store ?? .shared
    }

    private var filteredEntries: [DictionaryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return store.entries }
        return store.entries.filter { entry in
            entry.replacement.lowercased().contains(query)
                || entry.aliases.contains(where: { $0.lowercased().contains(query) })
        }
    }

    private var canAdd: Bool {
        !heardAsInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !replaceWithInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            quickAddBar
            Divider()
            toolbarRow
            Divider()
            if filteredEntries.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(filteredEntries) { entry in
                        DictionaryEntryRow(
                            entry: entry,
                            onToggle: { store.toggleEnabled(id: entry.id) },
                            onEdit: { editingEntry = entry },
                            onDelete: { store.remove(id: entry.id) }
                        )
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            if let statusBanner {
                Divider()
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
        }
        .sheet(item: $editingEntry) { entry in
            DictionaryEditSheet(entry: entry) { updated in
                store.update(updated)
            }
        }
    }

    private var quickAddBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Heard as (comma-separated, e.g. Scribe Kit, Scribe Kid)", text: $heardAsInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addRule)
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Replace with (e.g. ScribeKitt)", text: $replaceWithInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 190)
                    .onSubmit(addRule)
                Toggle("Aa", isOn: $caseSensitiveInput)
                    .toggleStyle(.button)
                    .help("Match exact capitalization")
                Button("Add", action: addRule)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canAdd)
            }
            Text("Applied automatically to final transcripts and live preview. Fixing a word inline after dictating also offers a one-click Add here.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
    }

    private var toolbarRow: some View {
        HStack(spacing: 10) {
            TextField("Filter dictionary", text: $searchText)
                .textFieldStyle(.roundedBorder)
            Text("\(store.entries.filter(\.isEnabled).count) active")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Menu {
                Button("Import JSON…", action: importRules)
                Button("Export JSON…", action: exportRules)
                    .disabled(store.entries.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Import or export dictionary")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            searchText.isEmpty ? "No Custom Words Yet" : "No Matching Rules",
            systemImage: searchText.isEmpty ? "character.book.closed" : "magnifyingglass",
            description: Text(
                searchText.isEmpty
                    ? "Add words, names, or phrases ScribeKitt tends to mishear."
                    : "Try a different filter."
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func addRule() {
        guard canAdd else { return }
        let target = replaceWithInput.trimmingCharacters(in: .whitespacesAndNewlines)
        store.addRule(heardAs: heardAsInput, replaceWith: target, caseSensitive: caseSensitiveInput)
        heardAsInput = ""
        replaceWithInput = ""
        caseSensitiveInput = false
        flashStatus("Saved rule for \"\(target)\"")
    }

    private func exportRules() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ScribeKitt-Dictionary.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try store.exportJSON().write(to: url, options: .atomic)
                flashStatus("Exported dictionary to \(url.lastPathComponent)")
            } catch {
                flashStatus("Export failed: \(error.localizedDescription)")
            }
        }
    }

    private func importRules() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let count = try store.importJSON(data)
                flashStatus("Imported \(count) rule\(count == 1 ? "" : "s")")
            } catch {
                flashStatus("Import failed: \(error.localizedDescription)")
            }
        }
    }

    private func flashStatus(_ message: String) {
        statusBanner = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if statusBanner == message { statusBanner = nil }
        }
    }
}

private struct DictionaryEntryRow: View {
    let entry: DictionaryEntry
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { entry.isEnabled }, set: { _ in onToggle() }))
                .labelsHidden()
                .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.replacement)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(entry.isEnabled ? .primary : .secondary)
                    if entry.caseSensitive {
                        Text("Aa")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Heard as: \(entry.aliases.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Edit rule")

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Remove rule")
        }
        .padding(.vertical, 3)
    }
}

private struct DictionaryEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let original: DictionaryEntry
    let onSave: (DictionaryEntry) -> Void

    @State private var replacement: String
    @State private var aliasesText: String
    @State private var caseSensitive: Bool

    init(entry: DictionaryEntry, onSave: @escaping (DictionaryEntry) -> Void) {
        self.original = entry
        self.onSave = onSave
        _replacement = State(initialValue: entry.replacement)
        _aliasesText = State(initialValue: entry.aliases.joined(separator: ", "))
        _caseSensitive = State(initialValue: entry.caseSensitive)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Dictionary Rule")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Replace with")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Correct spelling", text: $replacement)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Heard as (comma-separated)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. Scribe Kit, Scribe Kid", text: $aliasesText)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("Case sensitive", isOn: $caseSensitive)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let aliases = aliasesText
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    guard !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          !aliases.isEmpty else { return }
                    var updated = original
                    updated.replacement = replacement
                    updated.aliases = aliases
                    updated.caseSensitive = caseSensitive
                    onSave(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}
