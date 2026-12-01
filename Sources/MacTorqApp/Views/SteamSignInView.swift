import MacTorqCore
import SwiftUI

/// Steam sign-in inside MacTorq: username and password, then whichever Steam Guard step the
/// account uses (email code, authenticator code, or approval in the Steam Mobile app).
struct SteamSignInPanel: View {
    @ObservedObject var vm: AppViewModel
    /// Called after a successful sign-in when the user presses Done / Continue.
    var onFinished: () -> Void
    var finishTitle = "Done"

    @StateObject private var form = SignInForm()
    @FocusState private var focus: Field?

    enum Field { case username, password, code }

    final class SignInForm: ObservableObject {
        @Published var username = ""
        @Published var password = ""
        @Published var code = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch vm.signInPhase {
            case .idle, .failed:
                credentials
            case .working(let message):
                waiting(message)
            case .needsCode(let kind):
                guardCode(kind)
            case .awaitingMobileApproval:
                mobileApproval
            case .signedIn:
                signedIn
            }

            Label {
                Text("Your password goes straight to Valve's official SteamCMD and is never saved by MacTorq. Steam keeps its own sign-in token, so you only do this once.")
            } icon: {
                Image(systemName: "lock.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            if form.username.isEmpty { form.username = vm.steamAccount?.username ?? "" }
            focus = form.username.isEmpty ? .username : .password
        }
    }

    // MARK: - Steps

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Steam account name", text: $form.username)
                .textContentType(.username)
                .focused($focus, equals: .username)
                .onSubmit { focus = .password }
            SecureField("Password", text: $form.password)
                .textContentType(.password)
                .focused($focus, equals: .password)
                .onSubmit(submitCredentials)

            if case .failed(let message) = vm.signInPhase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Sign In", action: submitCredentials)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.username.trimmingCharacters(in: .whitespaces).isEmpty || form.password.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
    }

    private func waiting(_ message: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.regular)
            Text(message).font(.callout)
            Spacer()
            Button("Cancel") { vm.cancelSignIn() }
        }
        .padding(.vertical, 18)
    }

    private func guardCode(_ kind: SteamCMDOutput.SteamGuardKind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                kind == .email ? "Check your email" : "Open the Steam Mobile app",
                systemImage: kind == .email ? "envelope.badge" : "iphone.gen3")
                .font(.headline)
            Text(kind == .email
                 ? "Steam emailed a Steam Guard code to the address on this account."
                 : "Enter the code shown under Steam Guard in the Steam Mobile app.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Code", text: $form.code)
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .code)
                .onSubmit(submitCode)
                .onAppear { form.code = ""; focus = .code }
            HStack {
                Button("Cancel") { vm.cancelSignIn() }
                Spacer()
                Button("Continue", action: submitCode)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.code.trimmingCharacters(in: .whitespaces).count < 5)
            }
        }
    }

    private var mobileApproval: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                .font(.system(size: 30))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 6) {
                Text("Approve the sign-in on your phone").font(.headline)
                Text("Open the Steam Mobile app and confirm this sign-in. MacTorq continues automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    ProgressView().controlSize(.small)
                    Spacer()
                    Button("Cancel") { vm.cancelSignIn() }
                }
            }
        }
    }

    private var signedIn: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(Theme.live)
            VStack(alignment: .leading, spacing: 2) {
                Text("Signed in as \(vm.steamAccount?.username ?? form.username)").font(.headline)
                Text(vm.isSyncingLibrary ? (vm.librarySyncStatus ?? "Loading your library…") : "Your library is loading in the background.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(finishTitle, action: onFinished)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.vertical, 8)
    }

    // MARK: - Actions

    private func submitCredentials() {
        guard !form.username.trimmingCharacters(in: .whitespaces).isEmpty, !form.password.isEmpty else { return }
        vm.beginSignIn(username: form.username, password: form.password)
        // Not kept in view state any longer than needed.
        form.password = ""
    }

    private func submitCode() {
        guard form.code.trimmingCharacters(in: .whitespaces).count >= 5 else { return }
        vm.submitGuardCode(form.code)
        form.code = ""
    }
}

/// The sign-in sheet opened from the Library, Setup tab or menu bar.
struct SteamSignInSheet: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sign in to Steam")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("See, install and play your whole library — without opening Steam.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    vm.cancelSignIn()
                    vm.isShowingSignIn = false
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
            }
            SteamSignInPanel(vm: vm, onFinished: { vm.isShowingSignIn = false })
        }
        .padding(28)
        .frame(width: 480)
    }
}
