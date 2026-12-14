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
                    VStack(spacing: 28) {
                        BoothBrand()
                        ProgressView().accessibilityLabel("Connecting to Next Hit")
                    }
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

    @Environment(\.scenePhase) private var scenePhase
    @State private var showingPassword = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private enum Field { case email, key }

    private var ready: Bool {
        !busy && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 10) {
                    BoothBrand().layoutPriority(1)
                    if typeSize < .xxLarge {
                        GeometryReader { area in
                            let diameter = min(area.size.width, 148)
                            Vinyl(diameter: diameter)
                                .position(x: area.size.width - diameter / 2,
                                          y: area.size.height - diameter * 0.08)
                        }
                        .frame(height: 92)
                        .clipped()
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .frame(minHeight: 92)
                .overlay(alignment: .bottom) { Rectangle().fill(Booth.line).frame(height: 1) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("DJ sign-in")
                        .font(Booth.type(30, relativeTo: .largeTitle, strong: true))
                        .tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                    BoothMessage(text: "Sign in to manage events and song requests.")
                }
                .padding(.top, 8)
                VStack(alignment: .leading, spacing: 9) {
                    FieldLabel("Email address")
                    HStack(spacing: 12) {
                        fieldIcon("envelope")
                        TextField("Email address", text: $email, prompt: Text(verbatim: "dj@example.com").foregroundStyle(Booth.muted))
                            .keyboardType(.emailAddress)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .email)
                            .submitLabel(.next)
                            .onSubmit { focus = .key }
                    }
                    .modifier(BoothField(focused: focus == .email))
                }
                VStack(alignment: .leading, spacing: 9) {
                    FieldLabel("Password")
                    HStack(spacing: 12) {
                        fieldIcon("lock")
                        Group {
                            let prompt = Text("Enter password").foregroundStyle(Booth.muted)
                            if showingPassword { TextField("Password", text: $key, prompt: prompt) }
                            else { SecureField("Password", text: $key, prompt: prompt) }
                        }
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .key)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        Button {
                            showingPassword.toggle()
                            focus = .key
                        } label: {
                            Image(systemName: showingPassword ? "eye.slash" : "eye")
                                .foregroundStyle(Booth.muted)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(BoothTapStyle(scale: 0.88))
                        .padding(.trailing, -10)
                        .accessibilityLabel(showingPassword ? "Hide password" : "Show password")
                    }
                    .modifier(BoothField(focused: focus == .key))
                }
                if let error { BoothMessage(text: error, warning: true) }
                Button(action: signIn) {
                    if busy { ProgressView().tint(Booth.accent).accessibilityLabel("Signing in") }
                    else {
                        HStack(spacing: 10) {
                            Text("Sign In")
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(BoothButtonStyle(prominent: true))
                .disabled(!ready)
                .padding(.top, 6)
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.vertical, 30)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { showingPassword = false }
        }
    }

    private func fieldIcon(_ name: String) -> some View {
        Image(systemName: name).foregroundStyle(Booth.muted)
            .frame(width: 20).accessibilityHidden(true)
    }

    private func signIn() {
        guard ready else { return }
        busy = true
        error = nil
        focus = nil
        Task {
            defer { busy = false }
            do {
                try await app.signIn(email: email, key: key)
                key = ""
            } catch let issue as APIError where issue.status == 401 {
                self.error = "Check your email address and password."
                focus = .key
            } catch {
                self.error = (error as? APIError)?.message ?? "Couldn’t sign in. Check your connection and try again."
            }
        }
    }
}
