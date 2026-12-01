import Foundation

/// Current application version and semantic version comparison utilities.
public enum MacTorqVersion {
    public static let current = "1.2.0"

    /// Normalizes a version or git tag (e.g. `"v1.2.0"` -> `[1, 2, 0]`).
    public static func parseComponents(_ versionString: String) -> [Int] {
        let trimmed = versionString.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped: Substring
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            stripped = trimmed.dropFirst()
        } else {
            stripped = Substring(trimmed)
        }
        let corePart = stripped.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true).first ?? stripped
        return corePart.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// Returns true if `remoteTag` represents a strictly newer semantic version than `currentVersion`.
    public static func isNewer(remoteTag: String, than currentVersion: String = current) -> Bool {
        let remote = parseComponents(remoteTag)
        let local = parseComponents(currentVersion)
        let count = max(remote.count, local.count)
        guard count > 0 else { return false }
        for i in 0..<count {
            let r = i < remote.count ? remote[i] : 0
            let l = i < local.count ? local[i] : 0
            if r != l {
                return r > l
            }
        }
        return false
    }
}

/// Information about the latest GitHub release compared against the running build.
public struct ReleaseUpdateInfo: Sendable, Equatable, Codable {
    public var currentVersion: String
    public var latestVersion: String
    public var tagName: String
    public var title: String
    public var htmlURL: String
    public var body: String
    public var isUpdateAvailable: Bool

    public init(
        currentVersion: String = MacTorqVersion.current,
        latestVersion: String,
        tagName: String,
        title: String,
        htmlURL: String,
        body: String = "",
        isUpdateAvailable: Bool
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.tagName = tagName
        self.title = title
        self.htmlURL = htmlURL
        self.body = body
        self.isUpdateAvailable = isUpdateAvailable
    }
}

/// Queries the public GitHub Releases API (`https://api.github.com/repos/Alivavi0054/mactorq/releases/latest`)
/// on startup or on demand to check if a newer version of MacTorq is available.
public final class UpdateChecker: Sendable {
    public static let shared = UpdateChecker()
    public static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/Alivavi0054/mactorq/releases/latest")!

    public let endpointURL: URL

    public init(endpointURL: URL = UpdateChecker.latestReleaseEndpoint) {
        self.endpointURL = endpointURL
    }

    private struct GitHubReleasePayload: Decodable {
        var tag_name: String
        var name: String?
        var html_url: String?
        var body: String?
    }

    /// Parses a GitHub `/releases/latest` JSON payload and compares it with `currentVersion`.
    public static func parseReleaseData(
        _ data: Data,
        currentVersion: String = MacTorqVersion.current
    ) throws -> ReleaseUpdateInfo {
        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        let tag = payload.tag_name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLatest = (tag.hasPrefix("v") || tag.hasPrefix("V")) ? String(tag.dropFirst()) : tag
        let newer = MacTorqVersion.isNewer(remoteTag: tag, than: currentVersion)
        return ReleaseUpdateInfo(
            currentVersion: currentVersion,
            latestVersion: normalizedLatest,
            tagName: tag,
            title: payload.name ?? tag,
            htmlURL: payload.html_url ?? "https://github.com/Alivavi0054/MacTorq/releases/latest",
            body: payload.body ?? "",
            isUpdateAvailable: newer
        )
    }

    /// Queries the GitHub Releases API asynchronously and returns `ReleaseUpdateInfo`.
    public func checkForUpdates(currentVersion: String = MacTorqVersion.current) async throws -> ReleaseUpdateInfo {
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 8.0
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacTorq/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let info = try Self.parseReleaseData(data, currentVersion: currentVersion)
        if info.isUpdateAvailable {
            logNotice(.app, "Update available: MacTorq \(info.tagName) (current v\(currentVersion)) — \(info.htmlURL)")
        } else {
            logInfo(.app, "MacTorq v\(currentVersion) is up to date (latest release: \(info.tagName))")
        }
        return info
    }
}
