import SwiftUI
import UIKit

struct EventsView: View {
    @ObservedObject var app: AppState
    @State private var events: [EventSummary] = []
    @State private var loading = false
    @State private var fetched = false
    @State private var error: String?
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case create, settings
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    BoothBrand()
                    Text("Your events").font(Booth.type(27, relativeTo: .title, strong: true))
                        .accessibilityAddTraits(.isHeader)
                    Button("Create Event") { sheet = .create }
                        .buttonStyle(BoothButtonStyle(prominent: true))
                    if let error {
                        BoothMessage(text: error, warning: true)
                        Button("Try Again") { Task { await load() } }
                            .buttonStyle(BoothButtonStyle())
                    } else if loading && !fetched {
                        ProgressView("Loading events")
                    } else if fetched && events.isEmpty {
                        BoothMessage(text: "Create an event to get a guest link and QR code.")
                    }
                }
                .padding(.vertical, 14)
                .boothRow()
            }
            ForEach(events) { event in
                NavigationLink(value: event.id) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(event.name).font(Booth.type(18, relativeTo: .headline, strong: true))
                            .foregroundStyle(Booth.ink)
                        Text(event.state.label).font(Booth.type(14, relativeTo: .subheadline))
                            .foregroundStyle(event.state == .open ? Booth.accent : Booth.muted)
                        if let closesAt = event.closesAt {
                            BoothMessage(text: closesAt.cutoffLabel)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 9)
                    .frame(minHeight: 44, alignment: .leading)
                }
                .boothRow()
            }
        }
        .boothList()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { sheet = .settings } label: {
                    Image(systemName: "gearshape")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Settings")
            }
        }
        .task(id: app.path.isEmpty) {
            if app.path.isEmpty { await load() }
        }
        .refreshable { await load() }
        .sheet(item: $sheet) { item in
            switch item {
            case .create:
                CreateEventView(app: app) { created in
                    events.insert(created, at: 0)
                    app.path.append(created.id)
                }
            case .settings:
                NotificationSettings(app: app)
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let updated = try await app.api.events(token: app.requireToken())
            try Task.checkCancellation()
            events = updated
            fetched = true
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            app.handleAuthError(error)
            self.error = "Couldn’t update your events. Check your connection and try again."
        }
    }
}

struct CreateEventView: View {
    @ObservedObject var app: AppState
    let onCreated: (EventSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var duration = 24
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Event name").font(Booth.type(16, strong: true))
                        TextField("Event name", text: $name)
                            .modifier(BoothField())
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Request window").font(Booth.type(16, strong: true))
                        Menu {
                            ForEach([6, 12, 24, 48], id: \.self) { hours in
                                Button {
                                    duration = hours
                                } label: {
                                    if hours == duration { Label("\(hours) hours", systemImage: "checkmark") }
                                    else { Text("\(hours) hours") }
                                }
                            }
                        } label: {
                            Label("\(duration) hours", systemImage: "clock")
                                .font(Booth.type(17, strong: true))
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .accessibilityLabel("Request window")
                        .accessibilityValue("\(duration) hours")
                        BoothMessage(text: "The clock starts when you open requests.")
                    }
                    if let error { BoothMessage(text: error, warning: true) }
                    Button(saving ? "Creating…" : "Create Event") { Task { await create() } }
                        .buttonStyle(BoothButtonStyle(prominent: true))
                        .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(20)
            }
            .background(Booth.background.ignoresSafeArea())
            .navigationTitle("New Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func create() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let event = try await app.api.create(token: app.requireToken(), name: name, duration: duration)
            onCreated(event)
            dismiss()
        } catch {
            app.handleAuthError(error)
            self.error = error.localizedDescription
        }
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
    @ObservedObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Default alerts") {
                    ForEach(AlertMode.allCases) { mode in
                        Button {
                            Task { await change(mode) }
                        } label: {
                            HStack(spacing: 12) {
                                Text(mode.label).font(Booth.type(17))
                                Spacer()
                                if app.profile?.alerts == mode {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(app.profile?.alerts == mode ? .isSelected : [])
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
                        Text(profile.email).font(Booth.type(16)).boothRow()
                    }
                    Button("Sign Out", role: .destructive) { Task { await signOut() } }
                        .frame(minHeight: 44)
                        .disabled(busy)
                        .boothRow()
                    if let error { BoothMessage(text: error, warning: true).boothRow() }
                }
            }
            .boothList()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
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
