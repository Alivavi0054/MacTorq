import Foundation

/// Download and extraction of the official Sikarugir assets MacTorq needs to provision a
/// wrapper: the master wrapper template, a Wine engine, and the Steam client installer.
///
/// Every URL here points at an official origin and nothing else:
/// - `github.com/Sikarugir-App/Template` — master wrapper releases
/// - `github.com/Sikarugir-App/Engines` — Wine engine releases
/// - `raw.githubusercontent.com/Sikarugir-App/…` — the version manifests
/// - `cdn.{akamai,cloudflare}.steamstatic.com` — Valve's own Steam installer
///
/// `sikarugir.com` is deliberately absent: the Sikarugir project's own README flags that
/// domain as malware-serving and unaffiliated with the project.
public enum SikarugirAssets {

    // MARK: - Official origins

    public static let templateVersionManifestURL =
        "https://raw.githubusercontent.com/Sikarugir-App/Template/main/NewestVersion.txt"
    public static let engineListManifestURL =
        "https://raw.githubusercontent.com/Sikarugir-App/Engines/main/EngineList.txt"
    public static let templateReleaseBaseURL =
        "https://github.com/Sikarugir-App/Template/releases/download/v1.0"
    public static let engineReleaseBaseURL =
        "https://github.com/Sikarugir-App/Engines/releases/download/v1.0"

    /// Valve's official Steam installer, with a second official mirror as fallback.
    public static let steamInstallerURLs = [
        "https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe",
        "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe",
    ]

    /// Versions used when the manifests cannot be reached. Pinned to what was verified
    /// present in the releases, so an offline or rate-limited run still has a known-good
    /// target rather than failing outright.
    public static let fallbackTemplateVersion = "Template-1.0.24"
    public static let fallbackEngineVersion = "WS12WineSikarugir11.0_1"

    /// Engines MacTorq will select automatically, newest first.
    ///
    /// Only `WS12WineSikarugir*` builds are eligible. The list also contains `WS12WineCX*`
    /// (CrossOver-derived) and `WS12WhiskyWine*` builds; the latter are excluded on policy
    /// since Whisky is discontinued, and the CX engines are not the project's own line.
    public static func isEligibleEngine(_ name: String) -> Bool {
        name.hasPrefix("WS12WineSikarugir")
    }

    // MARK: - Version resolution

    /// Resolves the newest master wrapper template version from `NewestVersion.txt`.
    public static func resolveTemplateVersion(
        fetch: (String) throws -> Data = { try Self.fetchSynchronously($0) }
    ) -> String {
        guard let data = try? fetch(templateVersionManifestURL),
              let text = String(data: data, encoding: .utf8) else {
            return fallbackTemplateVersion
        }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Must look like "Template-1.0.24"; anything else means the manifest format moved.
        guard name.hasPrefix("Template-"), !name.contains("/") else {
            return fallbackTemplateVersion
        }
        return name
    }

    /// Resolves the newest eligible Wine engine from `EngineList.txt`, which is ordered
    /// newest-first.
    public static func resolveEngineVersion(
        fetch: (String) throws -> Data = { try Self.fetchSynchronously($0) }
    ) -> String {
        guard let data = try? fetch(engineListManifestURL),
              let text = String(data: data, encoding: .utf8) else {
            return fallbackEngineVersion
        }
        let candidates = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("/") }
        return candidates.first(where: isEligibleEngine) ?? fallbackEngineVersion
    }

    // MARK: - Synchronous fetch

    /// Downloads `urlString` with a bounded timeout.
    ///
    /// Synchronous on purpose: the whole provisioning pipeline is a sequential script driven
    /// from `mactorqctl setup` or a background task, and interleaving `async` through it buys
    /// nothing. The timeout is the part that matters — setup is meant to be startable before
    /// bed, and an unreachable host must fail rather than hang until morning.
    public static func fetchSynchronously(_ urlString: String, timeout: TimeInterval = 60) throws -> Data {
        guard let url = URL(string: urlString) else {
            throw RuntimeError.dependencyInstallationFailed(step: "download", detail: "Malformed URL \(urlString)")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout

        let box = Locked<(data: Data?, response: URLResponse?, error: Error?)>((nil, nil, nil))
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            box.set((data, response, error))
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + timeout + 10) == .success else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "download", detail: "Timed out after \(Int(timeout))s fetching \(urlString)")
        }

        let result = box.value
        if let error = result.error { throw error }
        if let http = result.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RuntimeError.dependencyInstallationFailed(
                step: "download", detail: "HTTP \(http.statusCode) from \(urlString)")
        }
        guard let data = result.data, !data.isEmpty else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "download", detail: "Empty response from \(urlString)")
        }
        return data
    }

    /// Streams `urlString` to `destination` with a bounded timeout, via a temporary file so a
    /// 160 MB engine never has to sit in memory and a partial transfer never looks complete.
    public static func downloadFile(
        from urlString: String,
        to destination: URL,
        timeout: TimeInterval = 900,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws {
        guard let url = URL(string: urlString) else {
            throw RuntimeError.dependencyInstallationFailed(step: "download", detail: "Malformed URL \(urlString)")
        }
        progress?("Downloading \(destination.lastPathComponent) from \(url.host ?? urlString)...")

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout

        let box = Locked<(url: URL?, response: URLResponse?, error: Error?)>((nil, nil, nil))
        let done = DispatchSemaphore(value: 0)
        // downloadTask streams to disk; its temporary file is removed when the handler
        // returns, so it must be moved out inside the callback.
        URLSession.shared.downloadTask(with: request) { tempURL, response, error in
            if let tempURL {
                let fm = FileManager.default
                let staged = tempURL.deletingLastPathComponent()
                    .appendingPathComponent("mactorq-staged-\(UUID().uuidString)")
                do {
                    try fm.moveItem(at: tempURL, to: staged)
                    box.set((staged, response, error))
                } catch {
                    box.set((nil, response, error))
                }
            } else {
                box.set((nil, response, error))
            }
            done.signal()
        }.resume()

        guard done.wait(timeout: .now() + timeout + 30) == .success else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "download", detail: "Timed out after \(Int(timeout))s fetching \(urlString)")
        }

        let result = box.value
        if let error = result.error { throw error }
        if let http = result.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if let staged = result.url { try? FileManager.default.removeItem(at: staged) }
            throw RuntimeError.dependencyInstallationFailed(
                step: "download", detail: "HTTP \(http.statusCode) from \(urlString)")
        }
        guard let staged = result.url else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "download", detail: "No file was written for \(urlString)")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: staged, to: destination)
    }

    /// Expands a `.tar.xz` archive into `directory` using the system `tar`.
    public static func extractTarXZ(
        at archiveURL: URL,
        into directory: URL,
        runCommand: (String, [String], [String: String]?) throws -> (exitCode: Int32, output: String)
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = try runCommand("/usr/bin/tar", ["-xJf", archiveURL.path, "-C", directory.path], nil)
        guard result.exitCode == 0 else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "extract \(archiveURL.lastPathComponent)", detail: result.output)
        }
    }
}
