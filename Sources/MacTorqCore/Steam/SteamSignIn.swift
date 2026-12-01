import Foundation

/// An in-app Steam sign-in, run through SteamCMD's own login prompts.
///
/// The flow mirrors what SteamCMD asks for: `login <user>` → `password:` → (optionally) a
/// Steam Guard code from email or the mobile authenticator, or an approval in the Steam
/// Mobile app. Each prompt is surfaced as an `Event` so the UI can show the matching field;
/// the answer goes back over the terminal with `submitCode`.
///
/// The password lives only in this object's memory for the length of the sign-in and is
/// cleared as soon as SteamCMD has accepted it. It is masked out of every line of output.
public final class SteamSignIn: @unchecked Sendable {

    public enum Event: Equatable, Sendable {
        case status(String)
        case needsGuardCode(SteamCMDOutput.SteamGuardKind)
        case awaitingMobileConfirmation
        case succeeded(SteamAccount)
        case failed(String)
    }

    private let steamCMD: SteamCMD
    private let username: String
    private let password = Locked("")
    private let onEvent: @Sendable (Event) -> Void
    private let state = Locked<(console: SteamCMDConsole?, code: String?, cancelled: Bool)>((nil, nil, false))

    public init(
        steamCMD: SteamCMD,
        username: String,
        password: String,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.steamCMD = steamCMD
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password.set(password)
        self.onEvent = onEvent
    }

    /// Starts the sign-in on a background thread.
    public func start() {
        Thread.detachNewThread { [self] in
            let result = run()
            password.set("")
            onEvent(result)
        }
    }

    /// Answers a Steam Guard prompt.
    public func submitCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return }
        state.withLock { $0.code = trimmed }
    }

    public func cancel() {
        let console = state.withLock { s -> SteamCMDConsole? in
            s.cancelled = true
            return s.console
        }
        console?.terminate()
    }

    private var isCancelled: Bool { state.value.cancelled }

    private func run() -> Event {
        guard !username.isEmpty, !password.value.isEmpty else {
            return .failed("Enter your Steam username and password.")
        }
        do {
            if !steamCMD.isInstalled {
                onEvent(.status("Installing Valve's SteamCMD..."))
                try steamCMD.ensureInstalled { [onEvent] in onEvent(.status($0)) }
            }
            onEvent(.status("Connecting to Steam..."))
            return try steamCMD.withConsole { console in
                state.withLock { $0.console = console }
                console.addRedaction(password.value)
                return try converse(with: console)
            }
        } catch SteamCMDError.cancelled {
            return .failed("Sign-in cancelled.")
        } catch {
            if isCancelled { return .failed("Sign-in cancelled.") }
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func converse(with console: SteamCMDConsole) throws -> Event {
        console.mark()
        console.send("login \(SteamCMD.quoted(username))")

        var answered: Set<String> = []
        // Everything seen this sign-in; `mark()` resets the console's buffer per prompt, but
        // the SteamID line can arrive before the password prompt.
        var transcript = ""
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            if isCancelled { throw SteamCMDError.cancelled }
            let output = console.waitFor(timeout: 2, isCancelled: { self.isCancelled }) { text in
                SteamCMDOutput.loginSignal(in: text) != nil
            }
            guard let output else {
                if !console.isRunning {
                    return .failed("SteamCMD exited during sign-in. \(console.collected.suffix(300))")
                }
                continue
            }
            transcript += output

            switch SteamCMDOutput.loginSignal(in: output) {
            case .needsPassword:
                guard !answered.contains("password") else {
                    return .failed("Steam rejected the username or password.")
                }
                answered.insert("password")
                console.mark()
                console.send(password.value)

            case .needsGuardCode(let kind):
                // The same prompt reappearing means the previous code was rejected.
                let key = "guard-\(answered.filter { $0.hasPrefix("guard") }.count)"
                if answered.contains(where: { $0.hasPrefix("guard") }) {
                    onEvent(.status("That code was not accepted — enter the newest one."))
                }
                answered.insert(key)
                onEvent(.needsGuardCode(kind))
                guard let code = waitForCode() else { throw SteamCMDError.cancelled }
                console.mark()
                console.send(code)
                onEvent(.status("Verifying code..."))

            case .awaitingMobileConfirmation:
                onEvent(.awaitingMobileConfirmation)
                console.mark()

            case .succeeded:
                password.set("")
                _ = console.waitForPrompt(timeout: 60)
                let account = SteamAccount(
                    username: username,
                    steamID64: SteamCMDOutput.steamID64(in: transcript) ?? steamCMD.savedAccount?.steamID64)
                steamCMD.saveAccount(account)
                logInfo(.runtime, "Signed in to Steam as \(username) through SteamCMD")
                return .succeeded(account)

            case .failed(let reason):
                return .failed(SteamCMDOutput.explainLoginFailure(reason))

            case .none:
                continue
            }
        }
        return .failed("Steam sign-in timed out.")
    }

    /// Blocks until the UI supplies a code (or the sign-in is cancelled).
    private func waitForCode() -> String? {
        while !isCancelled {
            if let code = state.withLock({ s -> String? in
                defer { s.code = nil }
                return s.code
            }) {
                return code
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }
}
