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
                    .frame(maxWidth: 440)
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
            .modifier(AppearancePreference())
            .task { await app.restore() }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await app.refreshPendingAccount()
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
    @Environment(\.boothPalette) private var palette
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
                ViewThatFits(in: .horizontal) {
                    HStack {
                        signInTitle.fixedSize()
                        Spacer(minLength: 12)
                        createAccountButton.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        signInTitle
                        createAccountButton
                    }
                }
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
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            FieldLabel("Password").fixedSize()
                            Spacer(minLength: 8)
                            forgotButton.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            FieldLabel("Password")
                            forgotButton
                        }
                    }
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
                    if busy { ProgressView().tint(palette.color).accessibilityLabel("Signing in") }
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
                if AppleAccountButton.enabled {
                    VStack(spacing: 12) {
                        BoothMessage(text: AccountSheet.retentionNotice)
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
                    .disabled(busy)
                }
                AppearancePicker()
                    .padding(.top, 4)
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

    private var signInTitle: some View {
        Text("DJ sign-in")
            .font(Booth.type(25, relativeTo: .title, strong: true))
            .tracking(-0.6)
            .accessibilityAddTraits(.isHeader)
    }

    private var createAccountButton: some View {
        Button("Create Account") { present(.register) }
            .buttonStyle(BoothButtonStyle(prominent: true, compact: true))
            .disabled(busy)
    }

    private var forgotButton: some View {
        Button("Forgot Password?") { present(.reset) }
            .font(Booth.type(14, relativeTo: .subheadline, strong: true))
            .foregroundStyle(palette.color)
            .frame(minHeight: 44)
            .buttonStyle(BoothTapStyle())
            .disabled(busy)
    }

    private func present(_ sheet: AccountAction) {
        focus = nil
        showingPassword = false
        error = nil
        key = ""
        action = sheet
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

enum AccountAction: Identifiable, Equatable {
    case register, reset, delete, confirm(deadline: Date)
    var id: String { title }
    var title: String {
        switch self {
        case .register: "Create Account"
        case .reset: "Reset Password"
        case .delete: "Delete Account"
        case .confirm: "Verify Email"
        }
    }
}

private struct AppleAccountButton: View {
    static var enabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "AppleAccountEnabled") as? String == "YES"
    }

    @Binding var error: String?
    @Environment(\.colorScheme) private var colorScheme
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
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 15))
    }
}

struct AccountSheet: View {
    @ObservedObject var app: AppState
    let action: AccountAction
    @State var email: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var password = ""
    @State private var confirmation = ""
    @State private var code = ""
    @State private var resetCodeSent = false
    @State private var canResend = true
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var appleCode: String?

    private enum Field { case email, code, password, confirmation }
    static let retentionNotice = "We delete verified accounts after 365 days without DJ activity."
    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch action {
                    case .register:
                        emailField
                        newPasswordFields
                        VStack(alignment: .leading, spacing: 7) {
                            Label("Start using Next Hit right away", systemImage: "clock")
                                .font(Booth.type(14, relativeTo: .subheadline, strong: true))
                                .foregroundStyle(Booth.violet)
                            BoothMessage(text: "We’ll email you a code after 24 hours. Confirm within 7 days of signing up or we’ll delete your account and events.")
                            BoothMessage(text: Self.retentionNotice)
                        }
                        submitButton.disabled(address.isEmpty || password.isEmpty || confirmation.isEmpty)
                    case .reset:
                        if resetCodeSent {
                            BoothMessage(text: "Check \(address) for instructions. Your 8-digit reset code expires in 10 minutes.")
                            codeField
                            newPasswordFields
                            submitButton.disabled(!EmailConfirmation.validCode(code) || password.isEmpty || confirmation.isEmpty)
                            resendButton
                            Button("Change Email") {
                                resetCodeSent = false
                                code = ""
                                password = ""
                                confirmation = ""
                                error = nil
                                focus = .email
                            }
                            .buttonStyle(BoothButtonStyle())
                        } else {
                            BoothMessage(text: "Enter the email address you use to sign in. We’ll send password reset instructions.")
                            emailField
                            Button("Send Reset Code", action: sendCode)
                                .buttonStyle(BoothButtonStyle(prominent: true))
                                .disabled(address.isEmpty)
                        }
                    case .confirm(let deadline):
                        BoothMessage(text: "Enter the code we emailed to \(address) by \(deadline.formatted(date: .abbreviated, time: .shortened)) to keep your account and events.")
                        codeField
                        submitButton.disabled(!EmailConfirmation.validCode(code))
                        resendButton
                    case .delete:
                        deletionForm
                    }
                    if busy { ProgressView().frame(maxWidth: .infinity) }
                    if let error { BoothMessage(text: error, warning: true) }
                }
                .disabled(busy)
                .padding(22)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(action.title)
            .boothSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
            }
            .confirmationDialog("Permanently delete your DJ account and all events?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Permanently", role: .destructive) { submit() }
                Button("Cancel", role: .cancel) { appleCode = nil }
            }
            .onChange(of: app.profile?.pendingConfirmation) { _, pending in
                if case .confirm = action, pending == nil { dismiss() }
            }
            .task(id: canResend) {
                guard !canResend else { return }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                canResend = true
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private var emailField: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel("Email address")
            TextField("Email address", text: $email, prompt: Text(verbatim: "dj@example.com").foregroundStyle(Booth.muted))
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(action == .register ? .next : .done)
                .onSubmit { focus = action == .register ? .password : nil }
                .modifier(BoothField(focused: focus == .email))
        }
    }

    private var newPasswordFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel("New password")
            SecureField("New password", text: $password)
                .textContentType(.newPassword)
                .focused($focus, equals: .password)
                .submitLabel(.next)
                .onSubmit { focus = .confirmation }
                .modifier(BoothField(focused: focus == .password))
            BoothMessage(text: "Use 12–128 characters.")
            FieldLabel("Confirm password").padding(.top, 8)
            SecureField("Confirm password", text: $confirmation)
                .textContentType(.newPassword)
                .focused($focus, equals: .confirmation)
                .submitLabel(.done)
                .onSubmit { focus = nil }
                .modifier(BoothField(focused: focus == .confirmation))
        }
    }

    private var codeField: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel("8-digit code")
            TextField("8-digit code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($focus, equals: .code)
                .modifier(BoothField(focused: focus == .code))
                .onChange(of: code) { _, value in
                    code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(8))
                    if EmailConfirmation.validCode(code) { focus = action == .reset ? .password : nil }
                }
        }
    }

    private var submitButton: some View {
        Button(action.title, action: submit)
            .buttonStyle(BoothButtonStyle(prominent: true))
    }

    @ViewBuilder private var resendButton: some View {
        if canResend {
            Button("Resend Code", action: sendCode)
                .buttonStyle(BoothButtonStyle())
        } else {
            BoothMessage(text: "Code requested. You can request another in a minute.")
        }
    }

    @ViewBuilder private var deletionForm: some View {
        BoothMessage(text: "Deleting \(address) permanently removes your events, QR links and song requests. This can’t be undone.", warning: true)
        if app.profile?.apple == true {
            if AppleAccountButton.enabled {
                BoothMessage(text: "Confirm your Apple identity to continue.")
                AppleAccountButton(error: $error) { value in
                    appleCode = value
                    confirmDelete = true
                }
            } else {
                BoothMessage(text: "Use the version of Next Hit you signed up with to confirm your identity.")
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                FieldLabel("Current password")
                SecureField("Current password", text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .modifier(BoothField(focused: focus == .password))
            }
            Button(role: .destructive) {
                focus = nil
                confirmDelete = true
            } label: {
                Label("Delete Account", systemImage: "trash")
                    .foregroundStyle(Booth.error)
            }
            .buttonStyle(BoothButtonStyle())
            .disabled(password.isEmpty)
        }
    }

    private func sendCode() {
        perform {
            switch action {
            case .confirm:
                try await app.api.resendConfirmation(token: app.requireToken())
            case .reset:
                try await app.api.sendResetCode(email: address)
                resetCodeSent = true
            default: return
            }
            code = ""
            canResend = false
            focus = .code
        }
    }

    private func submit() {
        if action == .register || action == .reset {
            guard (12...128).contains(password.utf16.count), password == password.trimmingCharacters(in: .whitespacesAndNewlines) else {
                error = "Use 12–128 characters with no spaces at either end."
                focus = .password
                return
            }
            guard confirmation == password else {
                error = "Passwords don’t match."
                focus = .confirmation
                return
            }
        }
        perform {
            switch action {
            case .register:
                let result = try await app.api.createAccount(email: address, password: password)
                try app.accept(result)
            case .reset:
                let result = try await app.api.verifyAccount([
                    "email": address, "purpose": "reset", "code": code, "password": password
                ])
                try app.accept(result)
            case .confirm:
                try await app.confirmAccount(code: code)
            case .delete:
                let proof = appleCode.map { ["code": $0] } ?? ["password": password]
                try await app.deleteAccount(proof: proof)
            }
            dismiss()
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        error = nil
        focus = nil
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() }
            catch {
                if app.profile != nil { app.handleAuthError(error) }
                self.error = error.localizedDescription
            }
        }
    }
}
