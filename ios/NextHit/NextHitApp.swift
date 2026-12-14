import AuthenticationServices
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
    @State private var action: AccountAction?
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
                VStack(spacing: 12) {
                    Button("Create Account") { action = .register }
                        .buttonStyle(BoothButtonStyle())
                    if Bundle.main.object(forInfoDictionaryKey: "AppleAccountEnabled") as? String == "YES" {
                        AppleAccountButton(error: $error) { code in
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    let result = try await app.api.verifyAccount(["code": code], apple: true)
                                    try app.accept(result)
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                    Button("Forgot Password?") { action = .reset }
                        .font(Booth.type(16, strong: true)).frame(minHeight: 44)
                }
                .disabled(busy)
            }
            .sheet(item: $action) { action in
                AccountSheet(app: app, action: action, email: email)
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

enum AccountAction: String, Identifiable {
    case register, reset, delete
    var id: String { rawValue }
    var title: String {
        switch self {
        case .register: "Create Account"
        case .reset: "Reset Password"
        case .delete: "Delete Account"
        }
    }
}

private struct AppleAccountButton: View {
    @Binding var error: String?
    let onCode: (String) -> Void

    var body: some View {
        SignInWithAppleButton(.continue) { request in
            request.requestedScopes = [.email]
        } onCompletion: { result in
            do {
                guard let identity = try result.get().credential as? ASAuthorizationAppleIDCredential,
                      let data = identity.authorizationCode,
                      let code = String(data: data, encoding: .utf8) else {
                    error = "Try signing in with Apple again."
                    return
                }
                onCode(code)
            } catch let issue as ASAuthorizationError where issue.code == .canceled {
                return
            } catch { self.error = error.localizedDescription }
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 15))
    }
}

struct AccountSheet: View {
    @ObservedObject var app: AppState
    let action: AccountAction
    @State var email: String
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var appleCode: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if action == .delete {
                        BoothMessage(text: "Permanently delete \(email), all your events, QR links and song requests. This cannot be undone.", warning: true)
                        if app.profile?.apple == true {
                            Text("Confirm your Apple identity to continue.")
                            AppleAccountButton(error: $error) { value in
                                appleCode = value
                                confirmDelete = true
                            }
                        } else {
                            SecureField("Current password", text: $password)
                                .textContentType(.password).modifier(BoothField())
                            Button("Delete Account", role: .destructive) { confirmDelete = true }
                                .disabled(password.isEmpty).frame(minHeight: 44)
                        }
                    } else if sent {
                        BoothMessage(text: "Check \(email) for instructions. Your 8-digit code expires in 10 minutes.")
                        TextField("Verification code", text: $code)
                            .keyboardType(.numberPad).textContentType(.oneTimeCode).modifier(BoothField())
                        SecureField("New password", text: $password)
                            .textContentType(.newPassword).modifier(BoothField())
                        SecureField("Confirm password", text: $confirmation)
                            .textContentType(.newPassword).modifier(BoothField())
                        BoothMessage(text: "Use at least 12 characters.")
                        Button(action.title) { submit() }
                            .buttonStyle(BoothButtonStyle(prominent: true))
                            .disabled(code.count != 8 || password.isEmpty || confirmation.isEmpty)
                        Button("Resend code") { submit(resend: true) }.frame(minHeight: 44)
                        Button("Change email") { sent = false; code = ""; error = nil }.frame(minHeight: 44)
                    } else {
                        BoothMessage(text: "We’ll send a verification code to your email address.")
                        TextField("Email address", text: $email)
                            .textContentType(.emailAddress).keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().modifier(BoothField())
                        Button("Send Code") { submit() }
                            .buttonStyle(BoothButtonStyle(prominent: true)).disabled(email.isEmpty)
                    }
                    if busy { ProgressView() }
                    if let error { BoothMessage(text: error, warning: true) }
                }
                .padding(24).disabled(busy)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(action.title)
            .navigationBarTitleDisplayMode(.inline)
            .boothSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
            }
            .confirmationDialog("Permanently delete your DJ account and all events?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Permanently", role: .destructive) { submit() }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func submit(resend: Bool = false) {
        guard !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                if action == .delete {
                    let proof = appleCode.map { ["code": $0] } ?? ["password": password]
                    try await app.deleteAccount(proof: proof)
                } else if !sent || resend {
                    try await app.api.sendCode(email: email, purpose: action.rawValue)
                    code = ""
                    sent = true
                    return
                } else {
                    guard password == confirmation else { error = "Passwords don’t match."; return }
                    let result = try await app.api.verifyAccount([
                        "email": email, "purpose": action.rawValue, "code": code, "password": password
                    ])
                    try app.accept(result)
                }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
