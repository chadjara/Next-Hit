import Combine
import SwiftUI
import UIKit

struct QueueScreen: View {
    @ObservedObject var app: AppState
    @StateObject private var model: QueueModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var appeared = false
    @State private var sheet: Panel?
    @State private var confirmingClose = false
    @State private var confirmingOpen = false
    @State private var pushRevision = 0

    private struct RefreshTask: Hashable {
        let tracking: Bool
        let pushRevision: Int
    }

    private enum Panel: Identifiable {
        case share, alerts, song(String)

        var id: String {
            switch self {
            case .share: "share"
            case .alerts: "alerts"
            case .song(let id): id
            }
        }
    }

    init(app: AppState, eventID: String) {
        self.app = app
        _model = StateObject(wrappedValue: QueueModel(eventID: eventID))
    }

    private var tracking: Bool {
        appeared && scenePhase == .active && app.path.last == model.eventID && sheet == nil && !model.unavailable
    }

    var body: some View {
        List {
            if model.unavailable {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Event unavailable").font(Booth.type(23, relativeTo: .title2, strong: true))
                    BoothMessage(text: "The request window may have ended.")
                }
                .padding(.vertical, 12)
                .boothRow()
            } else if let event = model.event {
                eventHeader(event)
                    .boothRow()
                Section {
                    ForEach(model.contents.songs) { song in
                        songButton(song)
                    }
                    if model.contents.songs.isEmpty && !model.stale {
                        BoothMessage(text: event.state == .draft ? "Open requests when you’re ready." : "No songs have been requested yet.")
                            .padding(.vertical, 9)
                            .boothRow()
                    }
                } header: {
                    Text("Queue").foregroundStyle(Booth.muted)
                        .font(Booth.type(15, relativeTo: .subheadline, strong: true))
                        .textCase(nil)
                }
            } else {
                if model.stale {
                    VStack(alignment: .leading, spacing: 14) {
                        BoothMessage(text: "Couldn’t load the queue. Check your connection.", warning: true)
                        Button("Try Again") { Task { await model.refresh(using: app) } }
                            .buttonStyle(BoothButtonStyle())
                    }
                    .boothRow()
                } else {
                    ProgressView("Loading queue").boothRow()
                }
            }
        }
        .boothList()
        .navigationTitle("Event")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.event != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        sheet = .alerts
                    } label: {
                        Image(systemName: "bell").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Event alerts")
                }
            }
        }
        .onAppear { appeared = true }
        .onDisappear { appeared = false; clearVisibleEvent() }
        .onChange(of: tracking, initial: true) { _, shouldTrack in
            if shouldTrack { PushCenter.shared.visibleEventID = model.eventID }
            else { clearVisibleEvent() }
        }
        .task(id: RefreshTask(tracking: tracking, pushRevision: pushRevision)) {
            guard tracking else { return }
            await runRefreshLoop()
        }
        .task(id: model.event?.closesAt) {
            guard let delay = model.secondsToExpiry else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, delay)))
                _ = model.hideExpired()
            } catch { }
        }
        .onChange(of: model.unavailable) { _, unavailable in
            if unavailable { sheet = nil }
        }
        .refreshable { await model.refresh(using: app) }
        .onReceive(PushCenter.shared.queueUpdate) { id in
            guard tracking, id == model.eventID else { return }
            pushRevision += 1
        }
        .confirmationDialog("Open requests?", isPresented: $confirmingOpen, titleVisibility: .visible) {
            Button("Open Requests") {
                Task { await model.mutate(using: app) { api, token in
                    try await api.setOpen(token: token, eventID: model.eventID, open: true)
                } }
            }
        } message: {
            if let event = model.event { Text("Guests can send songs for \(event.duration) hours from now.") }
        }
        .confirmationDialog("Close requests early?", isPresented: $confirmingClose, titleVisibility: .visible) {
            Button("Close Requests", role: .destructive) {
                Task { await model.mutate(using: app) { api, token in
                    try await api.setOpen(token: token, eventID: model.eventID, open: false)
                } }
            }
        } message: {
            if let cutoff = model.event?.closesAt {
                Text("You can manage this queue until \(cutoff.cutoffLabel).")
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .share:
                if let event = model.event { GuestShareView(event: event) }
            case .alerts:
                if model.event != nil { eventAlertSheet }
            case .song(let id):
                if let song = model.contents.songs.first(where: { $0.id == id }) {
                    SongActions(song: song) { status in
                        sheet = nil
                        mark(song, status: status)
                    }
                }
            }
        }
    }

    private func eventHeader(_ event: EventSummary) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(event.name)
                .font(Booth.type(28, relativeTo: .title, strong: true))
                .accessibilityAddTraits(.isHeader)
            Text(event.state.label)
                .font(Booth.type(15, relativeTo: .subheadline, strong: true))
                .foregroundStyle(event.state == .open ? Booth.accent : Booth.muted)
            if let cutoff = event.closesAt {
                BoothMessage(text: "\(event.state == .open ? "Closes" : "Queue available until") \(cutoff.cutoffLabel)")
            } else {
                BoothMessage(text: "\(event.duration)-hour request window")
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    Button("Guest Link & QR") { sheet = .share }
                        .buttonStyle(BoothButtonStyle())
                        .fixedSize(horizontal: true, vertical: false)
                    if event.state != .closed { requestControl(event).fixedSize(horizontal: true, vertical: false) }
                }
                VStack(spacing: 10) {
                    Button("Guest Link & QR") { sheet = .share }
                        .buttonStyle(BoothButtonStyle())
                    if event.state != .closed { requestControl(event) }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("\(event.requestCount) \(event.requestCount == 1 ? "request" : "requests")")
                    .font(Booth.type(16, strong: true))
                if let lastUpdate = model.lastUpdate {
                    BoothMessage(text: "Updated \(lastUpdate.formatted(.dateTime.hour().minute().second()))")
                }
                if model.stale {
                    BoothMessage(text: "Offline or out of date. Showing your last update.", warning: true)
                }
                if let failure = model.failure {
                    BoothMessage(text: failure, warning: true)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 13)
    }

    private func requestControl(_ event: EventSummary) -> some View {
        Button(event.state == .draft ? "Open Requests" : "Close Requests") {
            if event.state == .draft { confirmingOpen = true }
            else { confirmingClose = true }
        }
        .buttonStyle(BoothButtonStyle(prominent: event.state == .draft))
        .disabled(model.saving)
    }

    private func songButton(_ song: Song) -> some View {
        Button {
            model.markRead(song.id)
            sheet = .song(song.id)
        } label: {
            QueueRow(song: song, isNew: model.contents.newIDs.contains(song.id))
        }
        .buttonStyle(.plain)
        .boothRow()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Played", systemImage: "checkmark") { mark(song, status: .played) }.tint(Booth.field)
            Button("Play Next", systemImage: "forward.end") { mark(song, status: .next) }.tint(Booth.accentInk)
        }
        .accessibilityAction(named: Text("Play Next")) { mark(song, status: .next) }
        .accessibilityAction(named: Text("Mark Played")) { mark(song, status: .played) }
        .accessibilityAction(named: Text("Skip")) { mark(song, status: .skipped) }
    }

    private func mark(_ song: Song, status: SongStatus) {
        model.markRead(song.id)
        Task {
            await model.mutate(using: app) { api, token in
                try await api.mark(token: token, eventID: model.eventID, songID: song.id, status: status)
                return nil
            }
        }
    }

    private var eventAlertSheet: some View {
        NavigationStack {
            List {
                let selection = model.event?.alerts
                Button {
                    updateOverride(nil)
                } label: {
                    selectionRow("Use DJ Default", selected: selection == nil)
                }
                .boothRow()
                ForEach(AlertMode.allCases) { mode in
                    Button {
                        updateOverride(mode)
                    } label: {
                        selectionRow(mode.label, selected: mode == selection)
                    }
                    .boothRow()
                }
                if let effective = selection ?? app.profile?.alerts, effective != .off {
                    NotificationHint { Task { await app.enableAlerts() } }
                        .boothRow()
                }
                if let failure = model.failure {
                    BoothMessage(text: failure, warning: true).boothRow()
                }
            }
            .disabled(model.saving)
            .boothList()
            .navigationTitle("Event Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } }
            }
        }
    }

    private func updateOverride(_ mode: AlertMode?) {
        Task {
            await model.mutate(using: app) { api, token in
                let event = try await api.override(token: token, eventID: model.eventID, mode: mode)
                if let effective = event.alerts ?? app.profile?.alerts, effective != .off {
                    await app.enableAlerts()
                }
                return event
            }
        }
    }

    private func selectionRow(_ text: String, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Text(text).font(Booth.type(17))
            Spacer()
            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func clearVisibleEvent() {
        if PushCenter.shared.visibleEventID == model.eventID { PushCenter.shared.visibleEventID = nil }
    }

    private func runRefreshLoop() async {
        var firstRead = true
        while !Task.isCancelled && tracking {
            guard !model.hideExpired() else { return }
            await model.refresh(using: app, replacing: firstRead)
            firstRead = false
            guard tracking else { return }
            let delay = max(0.05, min(30, model.secondsToExpiry ?? 30))
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
        }
    }
}

struct QueueRow: View {
    let song: Song
    let isNew: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(song.displayTitle)
                    .font(Booth.type(18, relativeTo: .headline, strong: true))
                    .foregroundStyle(Booth.ink)
                    .lineLimit(size.isAccessibilitySize ? 3 : 2, reservesSpace: true)
                Text(song.artist ?? "Artist unavailable")
                    .font(Booth.type(14, relativeTo: .subheadline))
                    .foregroundStyle(Booth.muted)
                    .lineLimit(size.isAccessibilitySize ? 2 : 1, reservesSpace: true)
                HStack(spacing: 8) {
                    Text(song.status.label)
                        .foregroundStyle(song.status == .next ? Booth.accent : Booth.muted)
                    if !size.isAccessibilitySize { newBadge }
                }
                .font(Booth.type(13, relativeTo: .footnote, strong: song.status == .next))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 7) {
                Text("×\(song.count)")
                    .font(Booth.type(16, strong: true).monospacedDigit())
                    .foregroundStyle(Booth.ink)
                if size.isAccessibilitySize { newBadge }
                Image(systemName: "ellipsis").foregroundStyle(Booth.muted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 49, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(song.displayTitle), \(song.artist ?? "artist unavailable"), \(song.count) \(song.count == 1 ? "request" : "requests"), \(song.status.label)\(isNew ? ", new activity" : "")")
    }

    private var newBadge: some View {
        Text("New")
            .font(Booth.type(12, relativeTo: .caption, strong: true))
            .foregroundStyle(Booth.accent)
            .opacity(isNew ? 1 : 0)
            .accessibilityHidden(true)
    }
}

struct SongActions: View {
    let song: Song
    let onStatus: (SongStatus) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(song.displayTitle)
                        .font(Booth.type(22, relativeTo: .title2, strong: true))
                        .boothRow()
                    if let artist = song.artist { BoothMessage(text: artist).boothRow() }
                }
                if !song.links.isEmpty {
                    Section("Original links") {
                        ForEach(Array(song.links.enumerated()), id: \.element.id) { index, link in
                            Link(destination: link.url) {
                                Label(song.links.count == 1 ? "Open in \(link.service)" : "\(link.service) · Link \(index + 1)", systemImage: "arrow.up.right.square")
                                    .font(Booth.type(16))
                                    .frame(minHeight: 44, alignment: .leading)
                            }
                            .accessibilityHint("Opens the original link")
                            .boothRow()
                        }
                    }
                }
                Section("Status") {
                    ForEach(SongStatus.allCases) { status in
                        Button {
                            onStatus(status)
                        } label: {
                            HStack {
                                Text(status.label).font(Booth.type(17))
                                Spacer()
                                if song.status == status { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(song.status == status ? .isSelected : [])
                        .boothRow()
                    }
                }
            }
            .boothList()
            .navigationTitle("Song Actions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
