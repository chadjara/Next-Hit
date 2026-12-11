import SwiftUI

@main
struct NextHitApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppState()
    @StateObject private var push = PushCenter.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if app.starting {
                    ProgressView("Connecting to Next Hit")
                } else if let restoreError = app.restoreError {
                    VStack(alignment: .leading, spacing: 20) {
                        BoothBrand()
                        BoothMessage(text: restoreError, warning: true)
                        Button("Try Again") { Task { await app.restore() } }
                            .buttonStyle(BoothButtonStyle(prominent: true))
                    }
                    .padding(24)
                } else if app.profile != nil {
                    NavigationStack(path: $app.path) {
                        EventsView(app: app)
                            .navigationDestination(for: String.self) { id in
                                QueueScreen(app: app, eventID: id).id(id)
                            }
                    }
                } else {
                    SignInScreen(app: app)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Booth.background.ignoresSafeArea())
            .foregroundStyle(Booth.ink)
            .tint(Booth.accent)
            .preferredColorScheme(.dark)
            .task { await app.restore() }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await push.syncPermission(register: app.profile != nil)
                await app.uploadDeviceIfNeeded(push.deviceToken)
            }
            .task(id: app.profile?.email) {
                guard app.profile != nil else { return }
                await push.syncPermission(register: true)
                await app.uploadDeviceIfNeeded(push.deviceToken)
            }
            .onReceive(push.$route) { route in Task { app.openAlert(route) } }
            .onReceive(push.$deviceToken) { device in
                Task { await app.uploadDeviceIfNeeded(device) }
            }
        }
    }
}

struct SignInScreen: View {
    @ObservedObject var app: AppState
    @State private var email = ""
    @State private var key = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private enum Field { case email, key }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BoothBrand()
                    .padding(.bottom, 12)
                VStack(alignment: .leading, spacing: 8) {
                    Text("DJ sign-in")
                        .font(Booth.type(32, relativeTo: .largeTitle, strong: true))
                        .accessibilityAddTraits(.isHeader)
                    BoothMessage(text: "Use the email and access key from your pilot invitation.")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Email address").font(Booth.type(16, strong: true))
                    TextField("Email address", text: $email, prompt: Text("dj@example.com").foregroundStyle(Booth.muted))
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focus = .key }
                        .modifier(BoothField())
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Pilot access key").font(Booth.type(16, strong: true))
                    SecureField("Pilot access key", text: $key)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .key)
                        .onSubmit(signIn)
                        .modifier(BoothField())
                }
                if let error { BoothMessage(text: error, warning: true) }
                Button(busy ? "Signing In…" : "Sign In", action: signIn)
                    .buttonStyle(BoothButtonStyle(prominent: true))
                    .disabled(busy || email.isEmpty || key.isEmpty)
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func signIn() {
        guard !busy, !email.isEmpty, !key.isEmpty else { return }
        busy = true
        error = nil
        focus = nil
        Task {
            defer { busy = false }
            do {
                try await app.signIn(email: email, key: key)
                key = ""
            } catch {
                self.error = (error as? APIError)?.message ?? "Couldn’t sign in. Check your connection and try again."
            }
        }
    }
}
