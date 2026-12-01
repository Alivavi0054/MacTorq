import Foundation

/// Parsers for SteamCMD's console output.
///
/// Pure functions over text so they can be tested against captured output without a
/// network, an account, or SteamCMD itself.
public enum SteamCMDOutput {

    // MARK: - Terminal noise

    /// Strips ANSI escape sequences (SteamCMD colours its prompt) and carriage returns.
    public static func sanitize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var scalars = text.unicodeScalars.makeIterator()
        while let c = scalars.next() {
            if c == "\u{1B}" {
                // CSI: ESC [ params final-byte (0x40–0x7E).
                guard let next = scalars.next() else { break }
                if next == "[" {
                    while let p = scalars.next(), !(0x40...0x7E).contains(p.value) {}
                }
                continue
            }
            if c == "\r" { continue }
            out.append(c)
        }
        return String(out)
    }

    /// True when `text` ends at SteamCMD's interactive prompt, i.e. the last command finished.
    public static func endsAtPrompt(_ text: String) -> Bool {
        // Only the tail matters, and this runs on every chunk of output while waiting, so it
        // must not cost time proportional to a multi-megabyte app-info transcript.
        sanitize(String(text.suffix(64))).trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("Steam>")
    }

    // MARK: - Login

    public enum SteamGuardKind: String, Equatable, Sendable {
        /// Code from the Steam Mobile app's authenticator.
        case mobileAuthenticator
        /// Code Steam emailed to the account.
        case email
    }

    public enum LoginSignal: Equatable, Sendable {
        case needsPassword
        case needsGuardCode(SteamGuardKind)
        /// Steam asked the user to approve the sign-in in the Steam Mobile app.
        case awaitingMobileConfirmation
        case succeeded
        case failed(String)
    }

    /// The most recent login signal in `text`, scanning from the end so a stale prompt
    /// earlier in the buffer does not win over a newer result.
    public static func loginSignal(in text: String) -> LoginSignal? {
        let lines = sanitize(text).components(separatedBy: "\n")
        for raw in lines.reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            if lower.isEmpty { continue }
            if lower.hasPrefix("logging in user"), let reason = failureReason(in: line) {
                return .failed(reason)
            }
            if lower.hasPrefix("error") && lower.contains("login") {
                return .failed(failureReason(in: line) ?? line)
            }
            if lower.contains("waiting for user info...ok") || lower.contains("logged in ok") {
                return .succeeded
            }
            if lower.hasPrefix("two-factor code") || lower.contains("steam guard mobile authenticator code") {
                return .needsGuardCode(.mobileAuthenticator)
            }
            if lower.hasPrefix("steam guard code") {
                return .needsGuardCode(.email)
            }
            if lower.contains("confirm the login in the steam mobile app") {
                return .awaitingMobileConfirmation
            }
            if lower.hasSuffix("password:") {
                return .needsPassword
            }
        }
        return nil
    }

    /// `"Logging in user 'x' to Steam Public...FAILED (Invalid Password)"` → `"Invalid Password"`.
    static func failureReason(in line: String) -> String? {
        for marker in ["FAILED (", "ERROR ("] {
            guard let start = line.range(of: marker) else { continue }
            let rest = line[start.upperBound...]
            let reason = rest.split(separator: ")", maxSplits: 1).first.map(String.init) ?? String(rest)
            return reason.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// SteamCMD prints `Logging in user 'name' [U:1:12345] to Steam Public...`; the bracket
    /// holds the account ID, from which the 64-bit SteamID follows.
    public static func steamID64(in text: String) -> String? {
        guard let range = text.range(of: #"\[U:1:(\d+)\]"#, options: .regularExpression) else { return nil }
        let digits = text[range].dropFirst("[U:1:".count).dropLast()
        guard let accountID = UInt64(digits) else { return nil }
        return String(76_561_197_960_265_728 + accountID)
    }

    /// Plain-English explanation of a login failure reason SteamCMD reports.
    public static func explainLoginFailure(_ reason: String) -> String {
        let lower = reason.lowercased()
        if lower.contains("invalid password") || lower.contains("invalidpassword") {
            return "Steam rejected the username or password."
        }
        if lower.contains("rate limit") {
            return "Steam is rate-limiting sign-ins from this network. Wait a few minutes and try again."
        }
        if lower.contains("two-factor") || lower.contains("mismatch") || lower.contains("invalid login auth code") {
            return "That Steam Guard code was not accepted. Codes expire quickly — try the newest one."
        }
        if lower.contains("expired") {
            return "The Steam Guard code expired. Request a new one and try again."
        }
        if lower.contains("no connection") || lower.contains("service unavailable") || lower.contains("timeout") {
            return "Could not reach Steam. Check your internet connection."
        }
        if lower.contains("cached credentials") || lower.contains("account logon denied") {
            return "Your saved Steam sign-in has expired. Sign in again."
        }
        return "Steam sign-in failed (\(reason))."
    }

    // MARK: - Licences

    /// App IDs granted by every licence in `licenses_print` output.
    ///
    ///     License packageID 12345:
    ///      - State   : Active( flags 0 ) - Purchased : Fri Jan  1 00:00:00 2021 in "US", Steam Store
    ///      - Apps    : 244210, 244211, (2 in total)
    ///      - Depots  : 244211, 244212, (2 in total)
    ///
    /// Expired or revoked licences are skipped.
    public static func licensedAppIDs(in text: String) -> Set<Int> {
        var ids: Set<Int> = []
        var licenceActive = true
        for raw in sanitize(text).components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("License packageID") {
                licenceActive = true
                continue
            }
            if line.hasPrefix("- State") {
                let lower = line.lowercased()
                licenceActive = !(lower.contains("expired") || lower.contains("revoked") || lower.contains("pending"))
                continue
            }
            guard licenceActive, line.hasPrefix("- Apps"), let colon = line.firstIndex(of: ":") else { continue }
            var list = line[line.index(after: colon)...]
            if let paren = list.firstIndex(of: "(") { list = list[..<paren] }
            for item in list.split(separator: ",") {
                if let id = Int(item.trimmingCharacters(in: .whitespaces)) { ids.insert(id) }
            }
        }
        return ids
    }

    // MARK: - App info

    /// Every `"<appid>" { … }` block in `app_info_print` output, parsed.
    ///
    /// The blocks are interleaved with plain-text status lines (`AppID : 570, change number :
    /// …`) that are not KeyValues, so each block is located and parsed on its own rather than
    /// feeding the whole transcript to the parser.
    public static func appInfoBlocks(in text: String) -> [Int: KeyValues] {
        let lines = sanitize(text).components(separatedBy: "\n")
        var result: [Int: KeyValues] = [:]
        var i = 0
        while i < lines.count {
            let header = lines[i].trimmingCharacters(in: .whitespaces)
            guard header.count > 2, header.hasPrefix("\""), header.hasSuffix("\""),
                  let appID = Int(header.dropFirst().dropLast()),
                  i + 1 < lines.count, lines[i + 1].trimmingCharacters(in: .whitespaces) == "{" else {
                i += 1
                continue
            }
            // Brace-match outside quoted strings to find the end of this block.
            var depth = 0
            var end = i + 1
            var closed = false
            scan: while end < lines.count {
                var inQuote = false
                var previous: Character = " "
                for ch in lines[end] {
                    if ch == "\"" && previous != "\\" { inQuote.toggle() }
                    if !inQuote {
                        if ch == "{" { depth += 1 }
                        if ch == "}" {
                            depth -= 1
                            if depth == 0 { closed = true; break scan }
                        }
                    }
                    previous = ch
                }
                end += 1
            }
            guard closed else { break }
            let block = lines[i...end].joined(separator: "\n")
            if let parsed = try? KeyValues.parse(block), let body = parsed[String(appID)] {
                result[appID] = body
            }
            i = end + 1
        }
        return result
    }

    public static func appInfos(in text: String) -> [SteamAppInfo] {
        appInfoBlocks(in: text).compactMap { SteamAppInfo(appID: $0.key, appInfo: $0.value) }
    }

    // MARK: - Install progress

    /// One `app_update` progress line:
    ///
    ///     Update state (0x61) downloading, progress: 45.12 (1234567 / 2736000)
    public struct InstallProgress: Equatable, Sendable {
        public var stateCode: Int
        /// `downloading`, `verifying install`, `preallocating`, `committing`, …
        public var phase: String
        /// 0...1
        public var fraction: Double
        public var bytesDone: Int64
        public var bytesTotal: Int64
    }

    public static func installProgress(in line: String) -> InstallProgress? {
        let clean = sanitize(line)
        guard let match = clean.range(
            of: #"Update state \(0x([0-9a-fA-F]+)\) ([^,]+), progress: ([0-9.]+) \((\d+) / (\d+)\)"#,
            options: .regularExpression) else { return nil }
        let text = String(clean[match])
        let scanner = Scanner(string: text)
        _ = scanner.scanString("Update state (0x")
        guard let codeText = scanner.scanUpToString(")"), let code = Int(codeText, radix: 16) else { return nil }
        _ = scanner.scanString(")")
        guard let phase = scanner.scanUpToString(","),
              scanner.scanString(", progress:") != nil,
              let percent = scanner.scanDouble(),
              scanner.scanString("(") != nil,
              let done = scanner.scanInt64(),
              scanner.scanString("/") != nil,
              let total = scanner.scanInt64() else { return nil }
        return InstallProgress(
            stateCode: code,
            phase: phase.trimmingCharacters(in: .whitespaces),
            fraction: min(max(percent / 100, 0), 1),
            bytesDone: done,
            bytesTotal: total)
    }

    public enum InstallResult: Equatable, Sendable {
        case succeeded
        case failed(String)
    }

    /// `Success! App '570' fully installed.` / `ERROR! Failed to install app '570' (No subscription)`.
    public static func installResult(in text: String, appID: Int) -> InstallResult? {
        for raw in sanitize(text).components(separatedBy: "\n").reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Success!") && line.contains("'\(appID)'") { return .succeeded }
            if line.uppercased().hasPrefix("ERROR!") || line.hasPrefix("Error!") {
                return .failed(explainInstallFailure(line))
            }
        }
        return nil
    }

    static func explainInstallFailure(_ line: String) -> String {
        let lower = line.lowercased()
        if lower.contains("no subscription") {
            return "This Steam account does not own the game."
        }
        if lower.contains("disk space") || lower.contains("0x202") {
            return "Not enough free disk space for this game."
        }
        if lower.contains("0x602") || lower.contains("0x402") || lower.contains("timeout") {
            return "The download stalled — Steam's servers did not respond. Try again."
        }
        if lower.contains("invalid platform") {
            return "Steam has no Windows build of this game for this account."
        }
        if lower.contains("missing configuration") {
            return "Steam reported a missing configuration for this app; it may not be downloadable outside the Steam client."
        }
        return line
    }
}
