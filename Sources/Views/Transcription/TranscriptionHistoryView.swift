import SwiftUI
import SwiftData
import AppKit

@MainActor
internal struct TranscriptionHistoryView: View {
    @Query(sort: \TranscriptionRecord.date, order: .reverse) private var allRecords: [TranscriptionRecord]

    @State private var searchText = ""
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var isBusy = false
    @State private var showCopiedFeedback = false
    @State private var showQuickDictionarySheet = false

    @State private var selection: Set<TranscriptionRecord.ID> = []

    @State private var showDeleteSelectedConfirmation = false
    @State private var showClearAllConfirmation = false
    
    // Computed property for filtered records
    private var filteredRecords: [TranscriptionRecord] {
        if searchText.isEmpty {
            return allRecords
        }
        return allRecords.filter { record in
            record.matches(searchQuery: searchText)
        }
    }

    private var selectedRecords: [TranscriptionRecord] {
        allRecords.filter { selection.contains($0.id) }
    }

    private var primarySelection: TranscriptionRecord? {
        selectedRecords.first
    }
    
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search transcripts", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    copySelectedToClipboard()
                } label: {
                    Label(
                        showCopiedFeedback ? "Copied" : "Copy",
                        systemImage: showCopiedFeedback ? "checkmark" : "doc.on.doc"
                    )
                }
                .disabled(selectedRecords.isEmpty)

                Menu {
                    Button("Delete Selected…", role: .destructive) {
                        showDeleteSelectedConfirmation = true
                    }
                    .disabled(selectedRecords.isEmpty || isBusy)

                    Button("Clear All History…", role: .destructive) {
                        showClearAllConfirmation = true
                    }
                    .disabled(allRecords.isEmpty || isBusy)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("History actions")
            }
            .padding(12)

            Divider()
            VSplitView {
                listPane.frame(minHeight: 160)
                detailPane.frame(minHeight: 120)
            }
        }
        .onDeleteCommand {
            guard !selectedRecords.isEmpty else { return }
            showDeleteSelectedConfirmation = true
        }
        .confirmationDialog(
            "Delete Transcriptions",
            isPresented: $showDeleteSelectedConfirmation,
            titleVisibility: .visible
        ) {
            Button("Cancel", role: .cancel) {}
            Button(deleteSelectedButtonTitle, role: .destructive) {
                deleteSelectedRecords()
            }
        } message: {
            Text("This action cannot be undone.")
        }
        .confirmationDialog(
            "Clear All Transcription History",
            isPresented: $showClearAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                clearAllRecords()
            }
        } message: {
            Text("This will permanently delete all transcriptions.")
        }
        .alert("Error", isPresented: $showError) {
            Button("OK") { }
        } message: {
            Text(errorMessage)
        }
        .frame(
            minWidth: LayoutMetrics.TranscriptionHistory.minimumSize.width,
            minHeight: LayoutMetrics.TranscriptionHistory.minimumSize.height
        )
    }

    private var listPane: some View {
        VStack(spacing: 0) {
            if filteredRecords.isEmpty {
                TranscriptionHistoryEmptyContent(searchText: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(filteredRecords, selection: $selection) {
                    TableColumn("Date") { record in
                        Text(record.formattedDate)
                            .lineLimit(1)
                    }

                    TableColumn("Text") { record in
                        Text(record.preview)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var detailPane: some View {
        Group {
            if let record = primarySelection {
                TranscriptionDetailView(
                    record: record,
                    onTeachWord: { showQuickDictionarySheet = true }
                )
            } else {
                ContentUnavailableView(
                    "Select a Transcript",
                    systemImage: "doc.text",
                    description: Text("Choose a transcription above to read and copy it.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showQuickDictionarySheet) {
            QuickAddDictionarySheet()
        }
    }

    private var deleteSelectedButtonTitle: String {
        let count = selectedRecords.count
        if count <= 1 { return "Delete" }
        return "Delete \(count) Items"
    }

    private func copyToClipboard(_ text: String) {
        if TranscriptClipboard.copy(text) {
            showCopiedFeedback = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                showCopiedFeedback = false
            }
        }
    }

    private func copySelectedToClipboard() {
        let text = selectedRecords.map(\.text).joined(separator: "\n\n")
        guard !text.isEmpty else { return }
        copyToClipboard(text)
    }

    private func deleteSelectedRecords() {
        let records = selectedRecords
        guard !records.isEmpty else { return }

        isBusy = true
        Task {
            do {
                try await DataManager.shared.deleteRecords(records)
                await MainActor.run {
                    selection.removeAll()
                    isBusy = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = "Failed to delete records: \(error.localizedDescription)"
                    showError = true
                    isBusy = false
                }
            }
        }
    }

    private func clearAllRecords() {
        Task {
            isBusy = true
            do {
                try await DataManager.shared.deleteAllRecords()
            } catch {
                await MainActor.run {
                    errorMessage = "Failed to clear all records: \(error.localizedDescription)"
                    showError = true
                }
            }
            await MainActor.run {
                selection.removeAll()
                isBusy = false
            }
        }
    }
}

private struct TranscriptionHistoryEmptyContent: View {
    let searchText: String

    var body: some View {
        if searchText.isEmpty {
            ContentUnavailableView(
                "No Transcripts Yet",
                systemImage: "doc.text",
                description: Text("Your transcription history will appear here.")
            )
        } else {
            ContentUnavailableView(
                "No Results",
                systemImage: "magnifyingglass",
                description: Text("Try a different search term.")
            )
        }
    }
}

private struct TranscriptionDetailView: View {
    let record: TranscriptionRecord
    let onTeachWord: () -> Void

    private var wordCount: Int {
        record.text.split(whereSeparator: { $0.isWhitespace }).count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let model = record.modelUsed {
                    Text(ParakeetModel.displayName(forStoredValue: model))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if let duration = record.formattedDuration {
                    Label(duration, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("\(wordCount) \(wordCount == 1 ? "word" : "words")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button {
                    onTeachWord()
                } label: {
                    Label("Add to Dictionary…", systemImage: "character.book.closed")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Teach ScribeKitt a word from this transcript")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider()

            ScrollView {
                Text(record.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }
}

private struct QuickAddDictionarySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var heardAs = ""
    @State private var replaceWith = ""
    @State private var caseSensitive = false

    private var canSave: Bool {
        !heardAs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !replaceWith.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Word to Dictionary")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Heard as (wrong spelling, comma-separated)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. Scribe Kit", text: $heardAs)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Replace with (correct spelling)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. ScribeKitt", text: $replaceWith)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("Case sensitive", isOn: $caseSensitive)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Rule") {
                    CustomDictionaryStore.shared.addRule(
                        heardAs: heardAs,
                        replaceWith: replaceWith,
                        caseSensitive: caseSensitive
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
    }
}

// MARK: - Preview

#Preview("With Records") {
    let previewContainer: ModelContainer = {
        do {
            let container = try ModelContainer(for: TranscriptionRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let context = ModelContext(container)
            
            // Add sample data
            let sampleRecords = [
                TranscriptionRecord(text: "This is a sample transcription from OpenAI Whisper service. It demonstrates how the history view will look with longer text content.", provider: .openai, duration: 12.5),
                TranscriptionRecord(text: "Short test", provider: .local, duration: 2.1, modelUsed: "base"),
                TranscriptionRecord(text: "Another example transcription that shows how multiple records are displayed in the history view.", provider: .gemini, duration: 8.3)
            ]
            
            for record in sampleRecords {
                context.insert(record)
            }
            
            try context.save()
            return container
        } catch {
            fatalError("Failed to create preview container: \(error)")
        }
    }()
    
    return TranscriptionHistoryView()
        .modelContainer(previewContainer)
        .frame(
            width: LayoutMetrics.TranscriptionHistory.previewSize.width,
            height: LayoutMetrics.TranscriptionHistory.previewSize.height
        )
}

#Preview("Empty State") {
    let previewContainer: ModelContainer = {
        do {
            return try ModelContainer(for: TranscriptionRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        } catch {
            fatalError("Failed to create preview container: \(error)")
        }
    }()
    
    return TranscriptionHistoryView()
        .modelContainer(previewContainer)
        .frame(
            width: LayoutMetrics.TranscriptionHistory.previewSize.width,
            height: LayoutMetrics.TranscriptionHistory.previewSize.height
        )
}
