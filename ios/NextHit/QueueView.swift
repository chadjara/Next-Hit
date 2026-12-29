import Combine
import SwiftUI
import UIKit

struct QueueScreen: View {
    @ObservedObject var app: AppState
    @StateObject private var model: QueueModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var appeared = false
    @State private var sheet: Panel?
    @State private var confirmingPause = false
    @State private var confirmingDelete = false
    @State private var confirmingOpen = false
    @State private var openAfterSharing = false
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
        Group {
            if model.unavailable {
                ContentUnavailableView("Event unavailable", systemImage: "calendar.badge.clock",
                                       description: Text("The event was deleted or the request window ended."))
            } else if let event = model.event {
                QueueContent(event: event, contents: model.contents, lastUpdate: model.lastUpdate,
                             stale: model.stale, failure: model.failure, saving: model.saving,
                             onOpen: { confirmingOpen = true }, onShare: { sheet = .share },
                             onSong: { song in
                                 model.markRead(song.id)
                                 sheet = .song(song.id)
                             }, onMark: mark, onAlerts: { sheet = .alerts },
                             onPause: { confirmingPause = true }, onResume: resume,
                             onDelete: { confirmingDelete = true })
            } else if model.stale {
                VStack(spacing: 18) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle)
                    BoothMessage(text: "Couldn’t load the queue. Check your connection.", warning: true)
                    Button("Try Again") { Task { await model.refresh(using: app) } }
                        .buttonStyle(BoothButtonStyle())
                }
                .multilineTextAlignment(.center)
                .padding(24)
            } else {
                ProgressView("Loading queue")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .boothSheet()
        .navigationTitle("Queue")
        .toolbar(.visible, for: .navigationBar)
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
            if let event = model.event { Text("Guests can send songs for \(event.durationLabel) from now.") }
        }
        .confirmationDialog("Pause requests?", isPresented: $confirmingPause, titleVisibility: .visible) {
            Button("Pause Requests") {
                Task { await model.mutate(using: app) { api, token in
                    try await api.setOpen(token: token, eventID: model.eventID, open: false)
                } }
            }
        } message: {
            if let cutoff = model.event?.closesAt {
                Text("Guests can’t send songs while paused. Resume any time before \(cutoff.cutoffLabel). The QR code and expiration stay the same.")
            }
        }
        .alert("Delete event permanently?", isPresented: $confirmingDelete, presenting: model.event) { _ in
            Button("Delete Event", role: .destructive) {
                Task { await model.deleteEvent(using: app) }
            }
            Button("Cancel", role: .cancel) { }
        } message: { event in
            Text(event.deletionWarning)
        }
        .sheet(item: $sheet, onDismiss: {
            if openAfterSharing && model.event?.state == .draft { confirmingOpen = true }
            openAfterSharing = false
        }) { item in
            switch item {
            case .share:
                if let event = model.event {
                    GuestShareView(event: event, onOpenRequests: {
                        openAfterSharing = true
                        sheet = nil
                    })
                }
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

    private func resume() {
        Task {
            await model.mutate(using: app) { api, token in
                try await api.resume(token: token, eventID: model.eventID)
            }
        }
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
                    ChoiceRow(title: "Use Default", icon: "slider.horizontal.3", selected: selection == nil,
                              detail: app.profile?.alerts.label)
                }
                .buttonStyle(BoothTapStyle())
                .boothRow()
                ForEach(AlertMode.allCases) { mode in
                    Button {
                        updateOverride(mode)
                    } label: {
                        ChoiceRow(title: mode.label, icon: mode.icon, selected: mode == selection)
                    }
                    .buttonStyle(BoothTapStyle())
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
            .boothSheet()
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

struct QueueContent: View {
    @Environment(\.boothPalette) private var palette
    let event: EventSummary
    let contents: QueueContents
    let lastUpdate: Date?
    var stale = false
    var failure: String?
    var saving = false
    var onOpen: () -> Void = {}
    var onShare: () -> Void = {}
    var onSong: (Song) -> Void = { _ in }
    var onMark: (Song, SongStatus) -> Void = { _, _ in }
    var onAlerts: () -> Void = {}
    var onPause: () -> Void = {}
    var onResume: () -> Void = {}
    var onDelete: () -> Void = {}
    @State private var filter = QueueFilter.all
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        List {
            header
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowSeparator(.hidden)
                .boothRow()
            if event.state != .draft {
                Section {
                    let songs = contents.songs.filter { filter.includes($0.status) }
                    ForEach(songs) { song in songButton(song) }
                    if songs.isEmpty && !stale {
                        emptyState
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                            .listRowSeparator(.hidden)
                            .boothRow()
                    }
                } header: {
                    queueBar
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                }
            }
        }
        .boothList()
        .listSectionSpacing(8)
        .navigationTitle("Queue")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Event Alerts", systemImage: "bell") { onAlerts() }
                    Button("Guest Link & QR", systemImage: "qrcode") { onShare() }
                    if event.state == .open {
                        Divider()
                        Button("Pause Requests", systemImage: "pause") { onPause() }
                    } else if event.state == .closed {
                        Divider()
                        Button("Resume Requests", systemImage: "play") { onResume() }
                    }
                    Divider()
                    Button("Delete Event", systemImage: "trash", role: .destructive) { onDelete() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(saving)
                .accessibilityLabel("Event options")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if stale || failure != nil {
                VStack(alignment: .leading, spacing: 5) {
                    if stale { BoothMessage(text: "Offline or out of date. Pull down to retry.", warning: true) }
                    if let failure { BoothMessage(text: failure, warning: true) }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Booth.field)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if event.state == .draft {
                EventStatus(phase: .draft)
            } else if size >= .xxLarge {
                EventStatus(phase: event.state)
                guestCodeButton
            } else {
                HStack(spacing: 12) {
                    EventStatus(phase: event.state)
                    Spacer(minLength: 0)
                    guestCodeButton
                }
            }
            Text(event.name)
                .font(Booth.type(26, relativeTo: .title, strong: true))
                .tracking(-0.7)
                .accessibilityAddTraits(.isHeader)
            if event.state == .draft {
                BoothMessage(text: "Guests can scan the code now, but they can’t send songs yet. Open requests to start the request window of \(event.durationLabel).")
                Button(action: onOpen) {
                    Label("Open Requests", systemImage: "lock.open")
                }
                .buttonStyle(BoothButtonStyle(prominent: true))
                .padding(.top, 14)
                Button(action: onShare) {
                    Label("Guest Link & QR", systemImage: "qrcode")
                }
                .buttonStyle(BoothButtonStyle())
            } else if let cutoff = event.closesAt {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "clock").accessibilityHidden(true)
                    Text("\(event.state == .open ? "Closes" : "Queue available until") \(cutoff.cutoffLabel)")
                }
                    .font(Booth.type(14, relativeTo: .subheadline).monospacedDigit())
                    .foregroundStyle(Booth.muted)
                if event.state == .closed {
                    BoothMessage(text: "Requests are paused. The timer continues and your guests can use the same QR when you resume.")
                    Button(action: onResume) {
                        Label("Resume Requests", systemImage: "play.fill")
                    }
                    .buttonStyle(BoothButtonStyle(prominent: true))
                } else {
                    Button(action: onPause) {
                        Label("Pause Requests", systemImage: "pause.fill")
                    }
                    .buttonStyle(BoothButtonStyle())
                }
            }
        }
        .disabled(saving)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, event.state == .draft ? 24 : 8)
        .padding(.bottom, event.state == .draft ? 12 : 0)
    }

    private var guestCodeButton: some View {
        Button(action: onShare) {
            HStack(spacing: 8) {
                Image(systemName: "qrcode").accessibilityHidden(true)
                Text("Guest QR")
            }
            .fixedSize(horizontal: size < .xxLarge, vertical: false)
        }
        .buttonStyle(BoothButtonStyle(compact: true))
        .accessibilityLabel("Guest link and QR code")
    }

    private var queueBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack { summary; Spacer(minLength: 10); updated }
                VStack(alignment: .leading, spacing: 4) { summary; updated }
            }
            if !contents.songs.isEmpty {
                if size >= .xxLarge {
                    Menu {
                        Picker("Show songs", selection: $filter) {
                            ForEach(QueueFilter.allCases) { item in Text(item.rawValue).tag(item) }
                        }
                    } label: {
                        Label(filter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                            .font(Booth.type(16, strong: true))
                            .foregroundStyle(palette.color)
                            .frame(minHeight: 44)
                    }
                } else {
                    QueueTabs(selection: $filter)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, contents.songs.isEmpty ? 12 : 0)
        .background(Booth.background)
        .overlay(alignment: .bottom) { Rectangle().fill(Booth.line).frame(height: 0.5) }
    }

    private var summary: some View {
        Text(event.requestLabel)
            .font(Booth.type(15, relativeTo: .subheadline, strong: true).monospacedDigit())
            .foregroundStyle(Booth.ink)
    }

    @ViewBuilder private var updated: some View {
        if let lastUpdate {
            Text("Updated \(lastUpdate.formatted(.dateTime.hour().minute().second()))")
                .font(Booth.type(13, relativeTo: .footnote).monospacedDigit())
                .foregroundStyle(Booth.muted)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if contents.songs.isEmpty {
            VStack(spacing: 12) {
                Vinyl(diameter: 104).padding(.bottom, 8)
                Text(event.state == .open ? "Ready for requests" : "No songs requested")
                    .font(Booth.type(19, relativeTo: .headline, strong: true))
                if event.state == .open {
                    BoothMessage(text: "Share your QR code with guests. New songs will appear here automatically.")
                        .frame(maxWidth: 280)
                    Button(action: onShare) {
                        Label("Share Guest Link", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(BoothButtonStyle(prominent: true, compact: true))
                    .padding(.top, 6)
                }
            }
            .multilineTextAlignment(.center)
        } else {
            switch filter {
            case .all: EmptyView()
            case .pending: BoothMessage(text: "No songs waiting.")
            case .next: BoothMessage(text: "Mark a song Play Next to see it here.")
            case .history: BoothMessage(text: "Played and skipped songs will appear here.")
            }
        }
    }

    private func songButton(_ song: Song) -> some View {
        Button { onSong(song) } label: {
            QueueRow(song: song, isNew: contents.newIDs.contains(song.id))
        }
        .buttonStyle(BoothTapStyle())
        .boothRow()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Played", systemImage: "checkmark") { onMark(song, .played) }.tint(Booth.raised)
            Button("Play Next", systemImage: "forward.end") { onMark(song, .next) }.tint(palette.ink)
        }
        .accessibilityAction(named: Text("Play Next")) { onMark(song, .next) }
        .accessibilityAction(named: Text("Mark Played")) { onMark(song, .played) }
        .accessibilityAction(named: Text("Skip")) { onMark(song, .skipped) }
        .disabled(saving)
    }
}

struct QueueTabs: View {
    @Environment(\.boothPalette) private var palette
    @Binding var selection: QueueFilter
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(QueueFilter.allCases) { item in
                let selected = selection == item
                Button { selection = item } label: {
                    Text(item.rawValue)
                        .font(Booth.type(14, relativeTo: .subheadline, strong: true))
                        .foregroundStyle(selected ? palette.color : Booth.muted)
                        .frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(BoothTapStyle(scale: 0.91))
                .overlay(alignment: .bottom) {
                    if selected {
                        Capsule()
                            .fill(palette.color)
                            .frame(height: 3)
                            .matchedGeometryEffect(id: "selection", in: indicator)
                            .transition(.identity)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        // Animate just the controls. The live list must stay put during a refresh.
        .animation(reduceMotion ? nil : .spring(duration: 0.29, bounce: 0.18), value: selection)
    }
}

private extension SongStatus {
    var icon: String {
        switch self {
        case .pending: "clock"
        case .next: "forward.end.fill"
        case .played: "checkmark.circle"
        case .skipped: "minus.circle"
        }
    }
}

struct QueueRow: View {
    @Environment(\.boothPalette) private var palette
    let song: Song
    let isNew: Bool
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: song.displayTitle)
                    .font(Booth.type(18, relativeTo: .headline, strong: true))
                    .tracking(-0.3)
                    .foregroundStyle(Booth.ink)
                    .lineLimit(size.isAccessibilitySize ? 4 : 2)
                if let subtitle = song.displaySubtitle {
                    Text(verbatim: subtitle)
                        .font(Booth.type(15, relativeTo: .subheadline))
                        .foregroundStyle(Booth.muted)
                        .lineLimit(size.isAccessibilitySize ? 3 : 1)
                }
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Image(systemName: song.status.icon)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .animation(.easeOut(duration: 0.18), value: song.status)
                        Text(song.status.label)
                    }
                    .foregroundStyle(song.status == .next ? Booth.violet : Booth.muted)
                    if !size.isAccessibilitySize { newBadge }
                }
                .font(Booth.type(13, relativeTo: .footnote, strong: song.status == .next))
                .padding(.top, 3)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                Text("×\(song.count)")
                    .font(Booth.type(15, relativeTo: .subheadline, strong: true).monospacedDigit())
                    .foregroundStyle(song.count > 1 ? palette.color : Booth.muted)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 52, minHeight: 34)
                    .background(song.count > 1 ? palette.color.opacity(0.10) : Booth.field,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .fixedSize()
                if size.isAccessibilitySize { newBadge }
                Image(systemName: "ellipsis").foregroundStyle(Booth.muted)
            }
        }
        .padding(.vertical, 7)
        .frame(minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spokenLabel))
    }

    private var spokenLabel: String {
        let parts: [String?] = [song.displayTitle, song.displaySubtitle, song.requestLabel,
                                song.status.label, isNew ? "New activity" : nil]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    private var newBadge: some View {
        Text("New")
            .font(Booth.type(12, relativeTo: .caption, strong: true))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(palette.color, in: Capsule())
            .opacity(isNew ? 1 : 0)
            .accessibilityHidden(true)
    }
}

struct SongActions: View {
    @Environment(\.boothPalette) private var palette
    let song: Song
    let onStatus: (SongStatus) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: song.displayTitle)
                        .font(Booth.type(22, relativeTo: .title2, strong: true))
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle = song.displaySubtitle {
                        Text(verbatim: subtitle)
                            .font(Booth.type(15, relativeTo: .subheadline))
                            .foregroundStyle(Booth.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(song.requestLabel)
                        .foregroundStyle(palette.color)
                        .font(Booth.type(14, relativeTo: .footnote, strong: true))
                        .padding(.top, 5)
                }
                .padding(.vertical, 12)
                .boothRow()
                Section("Queue status") {
                    ForEach([SongStatus.next, .played, .skipped, .pending]) { status in
                        Button {
                            if status == song.status { dismiss() }
                            else { onStatus(status) }
                        } label: {
                            ChoiceRow(title: status.label, icon: status.icon, selected: status == song.status)
                        }
                        .buttonStyle(BoothTapStyle())
                        .boothRow()
                    }
                }
            }
            .boothList()
            .boothSheet()
            .navigationTitle("Song Actions")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDragIndicator(.visible)
    }
}
