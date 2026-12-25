import SwiftUI
import TempoCore

/// Signing in: the first user, another user, or new details for the user already signed in.
struct LoginView: View {
    enum Mode {
        case first, add, edit
    }

    private enum Field {
        case server, username, password
    }

    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let mode: Mode

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private var heading: String {
        switch mode {
        case .first: return "Sign in"
        case .add: return "Add a user"
        case .edit: return "Edit user"
        }
    }

    private var intro: String {
        switch mode {
        case .edit:
            return "Change the server address, username or password. Favourites, resume positions and locks are kept."
        default:
            return "Use the Xtream Codes details from your provider: the server address, your username and your password."
        }
    }

    private var ready: Bool {
        !server.trimmingCharacters(in: .whitespaces).isEmpty && !username.isEmpty && !password.isEmpty && !busy
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if mode == .first {
                    HStack(spacing: 10) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.title)
                            .foregroundStyle(Theme.accent)
                        Text("Tempo")
                            .font(.largeTitle.weight(.bold))
                            .foregroundStyle(Theme.text)
                    }
                    .padding(.top, 24)
                }
                Text(intro)
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 12) {
                    field("Server address", "http://example.com:8080") {
                        TextField("", text: $server)
                            .fieldKind(.address)
                            .focused($focus, equals: .server)
                            .submitLabel(.next)
                            .onSubmit { focus = .username }
                            .accessibilityIdentifier("server")
                    }
                    field("Username", "") {
                        TextField("", text: $username)
                            .fieldKind(.username)
                            .focused($focus, equals: .username)
                            .submitLabel(.next)
                            .onSubmit { focus = .password }
                            .accessibilityIdentifier("username")
                    }
                    field("Password", "") {
                        HStack {
                            Group {
                                if showPassword {
                                    TextField("", text: $password)
                                } else {
                                    SecureField("", text: $password)
                                }
                            }
                            .fieldKind(.password)
                            .focused($focus, equals: .password)
                            .submitLabel(.go)
                            .onSubmit { submit() }
                            .accessibilityIdentifier("password")
                            Button {
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .foregroundStyle(Theme.dim)
                            }
                            .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                        }
                    }
                }
                .noCapitals()
                .autocorrectionDisabled()

                if let error {
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("loginError")
                }

                Button(action: submit) {
                    HStack {
                        if busy { ProgressView().tint(.black) }
                        Text(busy ? "Checking…" : (mode == .edit ? "Save" : "Sign in"))
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .foregroundStyle(.black)
                    .background(ready ? Theme.accent : Theme.accent.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(!ready)
                .accessibilityIdentifier("signIn")

                Text("Plain http:// addresses work. If you leave out http://, it is added for you.")
                    .font(.footnote)
                    .foregroundStyle(Theme.faint)
            }
            .padding(20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(mode == .first ? "" : heading)
        .inlineTitle()
        #if os(macOS)
        .modifier(BackButton(shown: mode != .first) { dismiss() })
        #endif
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if mode == .edit, let a = app.repo.account, server.isEmpty {
                server = a.baseUrl
                username = a.username
                password = a.password
            }
        }
    }

    private func field<Content: View>(_ title: String, _ hint: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.dim)
            content()
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.stroke))
            if !hint.isEmpty {
                Text("For example \(hint)")
                    .font(.caption)
                    .foregroundStyle(Theme.faint)
            }
        }
    }

    private func submit() {
        guard ready else { return }
        focus = nil
        busy = true
        error = nil
        let (url, user, pass) = (server, username, password)
        Task {
            do {
                if mode == .edit {
                    let moved = try await app.repo.editAccount(url, user, pass)
                    app.show(moved ? "Saved. Your lists are being fetched from the new address." : "Saved")
                    if moved { app.repo.startSync() }
                    dismiss()
                } else {
                    try await app.repo.login(url, user, pass)
                    app.repo.startSync(app.repo.staleKinds())
                    if mode == .add { dismiss() }
                }
            } catch {
                let why = (error as? XtreamError)?.message ?? error.localizedDescription
                self.error = mode == .edit ? "\(why)\nNothing was changed." : why
            }
            busy = false
        }
    }
}

#if os(macOS)
/// A way back from a screen pushed inside a sheet, where the Mac has no bar to put one in.
private struct BackButton: ViewModifier {
    let shown: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if shown {
            content.toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", action: action)
                }
            }
        } else {
            content
        }
    }
}
#endif
