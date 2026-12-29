import SwiftUI
import UniformTypeIdentifiers

struct ExportSongsView: View {
    @Environment(\.boothPalette) private var palette
    @ObservedObject var app: AppState
    let events: [EventSummary]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var allEvents = true
    @State private var selectedID: String?
    @State private var includeStatus = true
    @State private var unavailable: Set<String> = []
    @State private var operation: Task<Void, Never>?
    @State private var progress = ""
    @State private var error: String?
    @State private var savedName: String?
    @State private var document: SongExportFile?
    @State private var saving = false
    @State private var refreshedEvents: [EventSummary]?
    @State private var loadFailed = false
    @State private var refreshID = 0

    private var currentEvents: [EventSummary] { refreshedEvents ?? events }

    var body: some View {
        NavigationStack {
            // Let the picker follow local cutoffs without polling the server.
            TimelineView(.explicit([Date.distantPast] + currentEvents.compactMap(\.closesAt).sorted())) { _ in
                let now = Date()
                let available = currentEvents.filter {
                    $0.requestCount > 0 && $0.state != .draft && !unavailable.contains($0.id)
                        && ($0.closesAt ?? .distantPast) > now
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if loadFailed {
                            BoothMessage(text: "Couldn’t load your events. Check your connection and try again.", warning: true)
                            Button("Try Again") {
                                loadFailed = false
                                refreshID += 1
                            }
                            .buttonStyle(BoothButtonStyle())
                        } else if refreshedEvents == nil && app.token != nil {
                            ProgressView("Loading events…").frame(maxWidth: .infinity)
                        } else if available.isEmpty {
                            emptyState
                        } else {
                            options(available)
                        }
                        if let error {
                            BoothMessage(text: error, warning: true)
                        } else if let savedName {
                            Label("Saved \(savedName)", systemImage: "checkmark.circle.fill")
                                .font(Booth.type(15, relativeTo: .subheadline))
                                .foregroundStyle(palette.color)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 28)
                    .frame(maxWidth: 500)
                    .frame(maxWidth: .infinity)
                }
            }
            .boothSheet()
            .navigationTitle("Export Songs")
            .task(id: refreshID) { await refreshEvents() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(operation == nil ? "Done" : "Cancel") {
                        operation?.cancel()
                        dismiss()
                    }
                }
            }
            .onDisappear { operation?.cancel() }
            .fileExporter(isPresented: $saving, document: document, contentType: .pdf,
                          defaultFilename: document?.name) { result in
                document = nil
                switch result {
                case .success(let url): savedName = url.lastPathComponent
                case .failure(let issue):
                    if (issue as? CocoaError)?.code != .userCancelled {
                        error = "Couldn’t save the PDF. Try another folder in Files."
                    }
                }
            }
        }
    }

    private func refreshEvents() async {
        guard refreshedEvents == nil, let session = app.token else { return }
        do {
            let updated = try await app.api.events(token: session)
            guard !Task.isCancelled, app.token == session else { return }
            let ordered = EventOrder.reconcile(updated.map(\.id), saved: events.map(\.id))
            let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            refreshedEvents = ordered.compactMap { byID[$0] }
        } catch {
            guard !Task.isCancelled, app.token == session else { return }
            app.handleAuthError(error)
            loadFailed = true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Vinyl(diameter: 108, label: Booth.violet).padding(.bottom, 8)
            Text("No songs to export")
                .font(Booth.type(22, relativeTo: .title2, strong: true))
            BoothMessage(text: "Once a guest requests a song, you can save the queue here. Export it before the event’s request window expires.")
                .frame(maxWidth: 310)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 35)
    }

    @ViewBuilder
    private func options(_ available: [EventSummary]) -> some View {
        let selection = allEvents ? available : available.filter { $0.id == selectedID }
        let count = selection.reduce(0) { $0 + $1.requestCount }
        let eventCount = selection.count == 1 ? "1 event" : "\(selection.count) events"
        HStack(spacing: 16) {
            Image(systemName: "doc.richtext")
                .font(.title)
                .foregroundStyle(Booth.violet)
                .frame(width: 56, height: 64)
                .background(Booth.field, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(count == 1 ? "1 request" : "\(count) requests")
                    .font(Booth.type(24, relativeTo: .title2, strong: true))
                BoothMessage(text: "\(eventCount) · PDF")
            }
        }
        .accessibilityElement(children: .combine)

        VStack(alignment: .leading, spacing: 12) {
            Toggle("All Events", isOn: $allEvents)
                .onChange(of: allEvents) { _, all in
                    if !all && !available.contains(where: { $0.id == selectedID }) {
                        selectedID = available.first?.id
                    }
                }
            if !allEvents {
                eventPicker(available, selected: selection.first)
                    .transition(.opacity)
            }
            Divider().overlay(Booth.line)
            Toggle("Include Song Status", isOn: $includeStatus)
            BoothMessage(text: "Each event lists titles, artists and request counts in queue order.")
        }
        .font(Booth.type(17))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: allEvents)
        .disabled(operation != nil)
        .onChange(of: allEvents) { clearFeedback() }
        .onChange(of: selectedID) { clearFeedback() }
        .onChange(of: includeStatus) { clearFeedback() }

        VStack(spacing: 12) {
            Button { startExport(selection) } label: {
                if operation != nil {
                    HStack {
                        ProgressView().tint(palette.color)
                        Text(progress)
                    }
                } else {
                    Label("Save PDF to Files", systemImage: "arrow.down.doc")
                }
            }
            .buttonStyle(BoothButtonStyle(prominent: true))
            .disabled(selection.isEmpty || operation != nil)
            if let cutoff = selection.compactMap(\.closesAt).min() {
                BoothMessage(text: selection.count == 1
                    ? "This queue is available until \(cutoff.cutoffLabel)."
                    : "Only events with requests are included. The first queue expires \(cutoff.cutoffLabel).")
            } else {
                BoothMessage(text: "This queue expired. Choose another event.")
            }
        }
        .multilineTextAlignment(.center)
    }

    private func eventPicker(_ available: [EventSummary], selected: EventSummary?) -> some View {
        Menu {
            Picker("Event", selection: Binding(get: { selected?.id }, set: { selectedID = $0 })) {
                if selected == nil { Text("Choose Event").tag(String?.none) }
                ForEach(available) { event in
                    Text(eventTitle(event)).tag(Optional(event.id))
                }
            }
        } label: {
            HStack(spacing: 12) {
                Text(selected.map(eventTitle) ?? "Choose Event")
                    .foregroundStyle(Booth.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down").foregroundStyle(palette.color)
            }
            .padding(14)
            .background(Booth.field, in: RoundedRectangle(cornerRadius: 14))
        }
        .accessibilityLabel("Event")
        .accessibilityValue(selected.map(eventTitle) ?? "Choose Event")
    }

    private func eventTitle(_ event: EventSummary) -> String {
        let matches = currentEvents.filter { $0.name == event.name }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == event.id }) else {
            return event.name
        }
        let cutoff = event.closesAt?.formatted(date: .abbreviated, time: .shortened) ?? event.requestLabel
        return "\(index + 1) · \(event.name) · \(cutoff)"
    }

    private func clearFeedback() {
        error = nil
        savedName = nil
    }

    private func startExport(_ selection: [EventSummary]) {
        guard !selection.isEmpty, operation == nil else { return }
        clearFeedback()
        progress = "Preparing PDF…"
        operation = Task { @MainActor in
            defer { operation = nil }
            let session = app.token
            var queues: [QueueSnapshot] = []
            for event in selection {
                guard !Task.isCancelled, app.token == session else { return }
                progress = "Loading event \(queues.count + 1) of \(selection.count)…"
                do {
                    let queue = try await app.api.queue(token: app.requireToken(), eventID: event.id)
                    guard !Task.isCancelled, app.token == session else { return }
                    guard queue.event.id == event.id, !queue.songs.isEmpty,
                          queue.songs.reduce(0, { $0 + $1.count }) == queue.event.requestCount else {
                        error = "Couldn’t load every song for \(eventTitle(event)). No PDF was saved. Try again."
                        return
                    }
                    queues.append(queue)
                } catch {
                    guard !Task.isCancelled, app.token == session else { return }
                    app.handleAuthError(error)
                    if let issue = error as? APIError, [404, 410].contains(issue.status) {
                        markUnavailable(event)
                    } else {
                        self.error = "Couldn’t load \(eventTitle(event)). No PDF was saved. Check your connection and try again."
                    }
                    return
                }
            }

            // The first queue may have expired while subsequent queues were loading.
            let generatedAt = queues.map(\.updatedAt).max() ?? Date()
            if let expired = queues.first(where: { ($0.event.closesAt ?? .distantPast) <= generatedAt }) {
                markUnavailable(expired.event)
                return
            }
            let data = SongRequestPDF.render(queues: queues, includeStatus: includeStatus, generatedAt: generatedAt)
            guard !data.isEmpty else {
                error = "Couldn’t create the PDF. Try again."
                return
            }
            document = SongExportFile(data: data, date: generatedAt, event: allEvents ? nil : selection.first)
            saving = true
        }
    }

    private func markUnavailable(_ event: EventSummary) {
        unavailable.insert(event.id)
        error = "\(eventTitle(event)) is no longer available. No PDF was saved. Review your selection and try again."
    }
}

private struct SongExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let data: Data
    let name: String

    init(data: Data, date: Date, event: EventSummary?) {
        self.data = data
        let localDay = date.ISO8601Format(Date.ISO8601FormatStyle(timeZone: .current)).prefix(10)
        let title = event?.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let prefix = title.flatMap { $0.utf8.count <= 160 ? $0 : nil } ?? "Songs"
        name = "Next Hit \(prefix) \(localDay)"
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
        name = configuration.file.preferredFilename ?? "Next Hit Songs"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
