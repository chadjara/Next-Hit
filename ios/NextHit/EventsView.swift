import SwiftUI
import UIKit

struct EventsView: View {
    @ObservedObject var app: AppState
    @State private var events: [EventSummary] = []
    @State private var fetched = false
    @State private var error: String?
    @State private var sheet: Sheet?
    @State private var refreshID = 0
    @Environment(\.scenePhase) private var scenePhase

    private enum Sheet: String, Identifiable {
        case create, settings, confirm
        var id: String { rawValue }
    }

    var body: some View {
        EventListContent(events: events, onCreate: { sheet = .create },
                         onSettings: { sheet = .settings }, fetched: fetched, error: error,
                         retry: { Task { await load() } },
                         pendingConfirmation: app.profile?.pendingConfirmation,
                         onConfirm: { sheet = .confirm })
            .task(id: app.path.isEmpty && scenePhase == .active) {
                if app.path.isEmpty && scenePhase == .active { await load() }
            }
            .refreshable {
                await load()
                await app.refreshPendingAccount()
            }
            .sheet(item: $sheet) { item in
                switch item {
                case .create:
                    CreateEventView(app: app) { created in
                        refreshID += 1
                        events.removeAll { $0.id == created.id }
                        events.insert(created, at: 0)
                        app.path.append(created.id)
                    }
                case .settings:
                    NotificationSettings(app: app)
                case .confirm:
                    if let profile = app.profile, let pending = profile.pendingConfirmation {
                        AccountSheet(app: app, action: .confirm(deadline: pending.deadline), email: profile.email)
                    }
                }
            }
            .onChange(of: app.profile?.pendingConfirmation) { _, pending in
                if sheet == .confirm, pending == nil { sheet = nil }
            }
    }

    private func load() async {
        refreshID += 1
        let current = refreshID
        do {
            let updated = try await app.api.events(token: app.requireToken())
            guard current == refreshID, !Task.isCancelled else { return }
            events = updated
            fetched = true
            error = nil
        } catch {
            guard current == refreshID, !Task.isCancelled else { return }
            app.handleAuthError(error)
            self.error = "Couldn’t update your events. Check your connection and try again."
        }
    }
}

struct EventListContent: View {
    let events: [EventSummary]
    let onCreate: () -> Void
    var onSettings: () -> Void = {}
    var fetched = true
    var error: String?
    var retry: () -> Void = {}
    var pendingConfirmation: EmailConfirmation?
    var onConfirm: () -> Void = {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    BoothBrand()
                    Spacer()
                    Button(action: onSettings) {
                        Image(systemName: "gearshape")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .foregroundStyle(Booth.ink)
                            .background(Booth.field, in: Circle())
                    }
                    .buttonStyle(BoothTapStyle(scale: 0.88))
                    .accessibilityLabel("Settings")
                }
                .padding(.vertical, 14)
                Divider().overlay(Booth.line)

                if let pendingConfirmation {
                    ConfirmationNotice(pending: pendingConfirmation, onConfirm: onConfirm)
                        .padding(.top, 18)
                }

                if let error {
                    VStack(alignment: .leading, spacing: 12) {
                        BoothMessage(text: error, warning: true)
                        Button("Try Again", action: retry).buttonStyle(BoothButtonStyle())
                    }
                    .padding(.top, 24)
                } else if !fetched {
                    ProgressView("Loading events").frame(maxWidth: .infinity).padding(.top, 60)
                }

                if !events.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack { heading; Spacer(minLength: 12); createButton }
                        VStack(alignment: .leading, spacing: 12) { heading; createButton }
                    }
                    .padding(.top, 28)
                    .padding(.bottom, 12)
                    ForEach([EventPhase.open, .draft, .closed], id: \.rawValue) { phase in
                        ForEach(events.filter { $0.state == phase }) { event in
                            NavigationLink(value: event.id) {
                                EventRow(event: event)
                            }
                            .buttonStyle(BoothTapStyle())
                            Divider().overlay(Booth.line)
                        }
                    }
                } else if fetched && error == nil {
                    VStack(spacing: 12) {
                        if pendingConfirmation == nil {
                            Vinyl(diameter: 136).padding(.bottom, 16)
                        }
                        Text("Your first event")
                            .font(Booth.type(24, relativeTo: .title2, strong: true))
                            .accessibilityAddTraits(.isHeader)
                        BoothMessage(text: "Create a queue and get a QR code for guests to request songs.")
                            .frame(maxWidth: 300)
                        Button(action: onCreate) {
                            Label("Create Event", systemImage: "plus")
                        }
                        .buttonStyle(BoothButtonStyle(prominent: true))
                        .padding(.top, 14)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, pendingConfirmation == nil ? 52 : 32)
                }
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(Booth.background.ignoresSafeArea())
        .navigationTitle("Events")
        .toolbar(.hidden, for: .navigationBar)
    }

    private var heading: some View {
        Text("Events")
            .font(Booth.type(29, relativeTo: .title, strong: true))
            .tracking(-0.8)
            .accessibilityAddTraits(.isHeader)
    }

    private var createButton: some View {
        Button(action: onCreate) { Label("New Event", systemImage: "plus") }
            .buttonStyle(BoothButtonStyle(prominent: true, compact: true))
    }
}

private struct ConfirmationNotice: View {
    let pending: EmailConfirmation
    let onConfirm: () -> Void

    var body: some View {
        // Change the prompt at each server-provided date without polling the API.
        TimelineView(.explicit([Date.distantPast, pending.dueAt, pending.deadline])) { timeline in
            let stage = pending.stage(at: timeline.date)
            let deadline = pending.deadline.formatted(date: .abbreviated, time: .shortened)
            VStack(alignment: .leading, spacing: 8) {
                Label(stage == .scheduled ? "Email confirmation scheduled" : "Email confirmation",
                      systemImage: "envelope.badge")
                    .font(Booth.type(15, relativeTo: .subheadline, strong: true))
                    .foregroundStyle(Booth.violet)
                    .accessibilityAddTraits(.isHeader)
                switch stage {
                case .scheduled:
                    let start = pending.dueAt.formatted(date: .abbreviated, time: .shortened)
                    BoothMessage(text: "We’ll email you a code on \(start). Confirm by \(deadline) to keep your account and events.")
                case .ready:
                    BoothMessage(text: "Enter your email code by \(deadline) to keep your account and events.")
                    Button("Verify Email", action: onConfirm)
                        .buttonStyle(BoothButtonStyle(prominent: true, compact: true))
                        .padding(.top, 4)
                case .expired:
                    BoothMessage(text: "The deadline to confirm your email was \(deadline). Sign in again to check your account.", warning: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Booth.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

private struct EventRow: View {
    let event: EventSummary
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: 14) {
            if size < .xxLarge {
                Vinyl(diameter: 56, label: event.state == .open ? Booth.accent : Booth.violet)
            }
            VStack(alignment: .leading, spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { metadata }
                    VStack(alignment: .leading, spacing: 5) { metadata }
                }
                Text(event.name)
                    .font(Booth.type(19, relativeTo: .headline, strong: true))
                    .tracking(-0.3)
                    .foregroundStyle(Booth.ink)
                    .multilineTextAlignment(.leading)
                Text(schedule)
                    .font(Booth.type(14, relativeTo: .subheadline))
                    .foregroundStyle(Booth.muted)
                    .multilineTextAlignment(.leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.footnote.bold())
                .foregroundStyle(Booth.muted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 20)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var metadata: some View {
        EventStatus(phase: event.state)
        if event.state != .draft {
            Text(event.requestLabel)
                .font(Booth.type(13, relativeTo: .footnote).monospacedDigit())
                .foregroundStyle(Booth.muted)
        }
    }

    private var schedule: String {
        guard let cutoff = event.closesAt else { return "\(event.duration) hours · Timer hasn’t started" }
        let when = cutoff.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        return event.state == .open ? "Closes \(when)" : "Queue until \(when)"
    }
}

struct CreateEventView: View {
    @ObservedObject var app: AppState
    let onCreated: (EventSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var name = ""
    @State private var duration = 24
    @State private var saving = false
    @State private var savedDraft: EventSummary?
    @State private var showOpeningError = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 10) {
                        FieldLabel("Event name")
                        TextField("Event name", text: $name,
                                  prompt: Text("e.g. Rooftop Sessions").foregroundStyle(Booth.muted))
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .focused($focused)
                            .modifier(BoothField(focused: focused))
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        FieldLabel("Request window")
                        let columns = typeSize.isAccessibilitySize ? 1 : (typeSize >= .xxLarge ? 2 : 4)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                            ForEach([6, 12, 24, 48], id: \.self) { hours in
                                durationButton(hours)
                            }
                        }
                        BoothMessage(text: "Guests can send songs for \(duration) hours from the moment you open requests.")
                    }
                    Divider().overlay(Booth.line)
                    if let error { BoothMessage(text: error, warning: true) }
                    VStack(spacing: 12) {
                        Button { Task { await create(openNow: true) } } label: {
                            if saving {
                                ProgressView().tint(Booth.accent).accessibilityLabel("Saving event")
                            } else {
                                Text("Create & Open Requests")
                            }
                        }
                        .buttonStyle(BoothButtonStyle(prominent: true))
                        Button { Task { await create(openNow: false) } } label: {
                            Label("Save as Draft", systemImage: "calendar.badge.clock")
                        }
                        .buttonStyle(BoothButtonStyle())
                        BoothMessage(text: "Save a draft to print the QR code now and open requests later.")
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 6)
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .disabled(saving || savedDraft != nil)
                .padding(.horizontal, 20)
                .padding(.vertical, 30)
                .frame(maxWidth: 500)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .boothSheet()
            .navigationTitle("New Event")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(saving)
            .alert("Event saved", isPresented: $showOpeningError) {
                Button("View Queue") {
                    if let savedDraft { finish(savedDraft) }
                }
            } message: {
                Text("We couldn’t confirm that requests opened. Check the queue before sharing your code.")
            }
        }
    }

    private func durationButton(_ hours: Int) -> some View {
        let selected = hours == duration
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Button {
            duration = hours
            focused = false
        } label: {
            Text("\(hours)h")
                .font(Booth.type(16, strong: true))
                .foregroundStyle(selected ? Booth.violet : Booth.ink)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(selected ? Booth.violet.opacity(0.16) : Booth.field, in: shape)
                .overlay { shape.strokeBorder(selected ? Booth.violet : Booth.line, lineWidth: selected ? 2 : 1) }
                .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(BoothTapStyle(scale: 0.92))
        .accessibilityLabel("\(hours) hours")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func create(openNow: Bool) async {
        guard !saving else { return }
        saving = true
        error = nil
        focused = false
        defer { saving = false }
        do {
            let token = try app.requireToken()
            let draft = try await app.api.create(token: token, name: name, duration: duration)
            if openNow {
                do {
                    let opened = try await app.api.setOpen(token: token, eventID: draft.id, open: true)
                    finish(opened)
                } catch {
                    // A lost response may still have started the timer. Never create a duplicate event.
                    app.handleAuthError(error)
                    savedDraft = draft
                    showOpeningError = true
                }
            } else {
                finish(draft)
            }
        } catch {
            app.handleAuthError(error)
            self.error = error.localizedDescription
        }
    }

    private func finish(_ event: EventSummary) {
        onCreated(event)
        dismiss()
    }
}

struct NotificationHint: View {
    @ObservedObject var push = PushCenter.shared
    let enable: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        if push.authorization == .denied {
            BoothMessage(text: "Notifications are off in iOS Settings. You can still use the queue.")
            Button("Open iOS Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(BoothButtonStyle())
        } else if push.authorization == .notDetermined {
            Button("Enable iOS Notifications", action: enable)
                .buttonStyle(BoothButtonStyle())
        } else if let message = push.registrationMessage {
            BoothMessage(text: message, warning: true)
        }
    }
}

struct NotificationSettings: View {
    @State private var accountAction: AccountAction?
    @ObservedObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let pending = app.profile?.pendingConfirmation {
                    ConfirmationNotice(pending: pending) {
                        accountAction = .confirm(deadline: pending.deadline)
                    }
                    .disabled(busy)
                    .boothRow()
                }
                Section("Request alerts") {
                    BoothMessage(text: "Choose a default for all events. You can change it for individual queues.").boothRow()
                    ForEach(AlertMode.allCases) { mode in
                        Button {
                            Task { await change(mode) }
                        } label: {
                            ChoiceRow(title: mode.label, icon: mode.icon, selected: app.profile?.alerts == mode)
                        }
                        .buttonStyle(BoothTapStyle())
                        .disabled(busy)
                        .boothRow()
                    }
                    if app.profile?.alerts != .off {
                        NotificationHint { Task { await app.enableAlerts() } }
                            .boothRow()
                    }
                }
                Section("Account") {
                    if let profile = app.profile {
                        Label(profile.email, systemImage: "person.crop.circle").font(Booth.type(16)).boothRow()
                        BoothMessage(text: AccountSheet.retentionNotice).boothRow()
                    }
                    Button("Sign Out") { Task { await signOut() } }
                        .frame(minHeight: 44)
                        .disabled(busy)
                        .boothRow()
                    Button(role: .destructive) { accountAction = .delete } label: {
                        Label("Delete Account", systemImage: "trash")
                            .frame(minHeight: 44)
                            .foregroundStyle(Booth.error)
                    }
                    .disabled(busy)
                    .boothRow()
                    if let error { BoothMessage(text: error, warning: true).boothRow() }
                }
            }
            .boothList()
            .navigationTitle("Settings")
            .boothSheet()
            .sheet(item: $accountAction) { action in
                AccountSheet(app: app, action: action, email: app.profile?.email ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func change(_ mode: AlertMode) async {
        await perform { try await app.setDefaultAlerts(mode) }
    }

    private func signOut() async {
        await perform { try await app.signOut(); dismiss() }
    }

    private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do { try await action() }
        catch {
            app.handleAuthError(error)
            self.error = error.localizedDescription
        }
    }
}
