import CryptoKit
import Foundation

/// A replacement Windows DLL a game needs because Wine's builtin one is incomplete.
///
/// The file is downloaded once from a pinned URL, accepted only if its SHA-256 matches, and
/// copied into the prefix's `system32`. A per-executable `native,builtin` override
/// (`HKCU\Software\Wine\AppDefaults\<exe>\DllOverrides`) makes only that game load it, so
/// every other program in the prefix keeps Wine's builtin.
public struct NativeDLLPatch: Codable, Equatable, Sendable {
    /// DLL name without extension, e.g. `d2d1`.
    public var dllName: String
    public var downloadURL: String
    /// Lowercase hex SHA-256 of the DLL at `downloadURL`.
    public var sha256: String

    public init(dllName: String, downloadURL: String, sha256: String) {
        self.dllName = dllName
        self.downloadURL = downloadURL
        self.sha256 = sha256.lowercased()
    }

    var fileName: String { "\(dllName).dll" }

    /// The verified DLL in `cacheDirectory`, downloading it first if it is missing or wrong.
    public func cachedDLL(in cacheDirectory: URL, progress: (@Sendable (String) -> Void)? = nil) throws -> URL {
        let fm = FileManager.default
        let folder = cacheDirectory.appendingPathComponent(sha256, isDirectory: true)
        let cached = folder.appendingPathComponent(fileName)
        if Self.sha256Hex(of: cached) == sha256 { return cached }

        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.removeItem(at: cached)
        try SikarugirAssets.downloadFile(from: downloadURL, to: cached, timeout: 120, progress: progress)
        let actual = Self.sha256Hex(of: cached)
        guard actual == sha256 else {
            try? fm.removeItem(at: cached)
            throw RuntimeError.dependencyInstallationFailed(
                step: "\(fileName) patch",
                detail: "Downloaded \(fileName) has SHA-256 \(actual ?? "unreadable"), expected \(sha256). Not installed.")
        }
        return cached
    }

    /// Copies `dll` into the prefix's `system32` (keeping Wine's file as `<name>_orig.dll`)
    /// and adds the override for `executableName` to `user.reg`.
    public func install(_ dll: URL, intoPrefix prefixURL: URL, forExecutable executableName: String) throws {
        let fm = FileManager.default
        let sys32 = prefixURL.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
        let target = sys32.appendingPathComponent(fileName)
        let backup = sys32.appendingPathComponent("\(dllName)_orig.dll")

        if Self.sha256Hex(of: target) != sha256 {
            if fm.fileExists(atPath: target.path), !fm.fileExists(atPath: backup.path) {
                try fm.moveItem(at: target, to: backup)
            } else {
                try? fm.removeItem(at: target)
            }
            try fm.copyItem(at: dll, to: target)
        }

        let userReg = prefixURL.appendingPathComponent("user.reg")
        let existing = (try? String(contentsOf: userReg, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        let updated = Self.applyingAppOverride(to: existing, executable: executableName, dll: dllName)
        if updated != existing {
            try Data(updated.utf8).write(to: userReg, options: .atomic)
        }
    }

    /// Whether the verified DLL is in `system32` and enabled for `executableName`.
    public func isInstalled(inPrefix prefixURL: URL, forExecutable executableName: String) -> Bool {
        let dll = prefixURL.appendingPathComponent("drive_c/windows/system32/\(fileName)")
        guard Self.sha256Hex(of: dll) == sha256.lowercased(),
              let reg = try? String(contentsOf: prefixURL.appendingPathComponent("user.reg"), encoding: .utf8)
        else { return false }
        return Self.applyingAppOverride(to: reg, executable: executableName, dll: dllName) == reg
    }

    /// Sets `"<dll>"="native,builtin"` under `[Software\\Wine\\AppDefaults\\<exe>\\DllOverrides]`.
    public static func applyingAppOverride(to regContent: String, executable: String, dll: String) -> String {
        let header = "[Software\\\\Wine\\\\AppDefaults\\\\\(executable)\\\\DllOverrides]"
        let entry = "\"\(dll)\"=\"native,builtin\""
        var lines = regContent.components(separatedBy: "\n")
        guard let idx = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(header.lowercased())
        }) else {
            var suffix = regContent
            if !suffix.hasSuffix("\n") { suffix.append("\n") }
            return suffix + "\n\(header) 1700000000\n\(entry)\n"
        }
        var j = idx + 1
        while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
            let t = lines[j].trimmingCharacters(in: .whitespaces).lowercased()
            if t == entry.lowercased() { return regContent }
            if t.hasPrefix("\"\(dll.lowercased())\"=") { lines.remove(at: j) } else { j += 1 }
        }
        lines.insert(entry, at: idx + 1)
        return lines.joined(separator: "\n")
    }

    static func sha256Hex(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
