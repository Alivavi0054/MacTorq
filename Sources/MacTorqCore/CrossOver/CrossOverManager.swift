import Foundation

public enum CrossOverError: Error, CustomStringConvertible, Equatable {
    case bottleNotFound(String)
    case proxyDLLNotFound(String)
    case ioError(String)

    public var description: String {
        switch self {
        case let .bottleNotFound(path):
            "CrossOver bottle not found at \(path)"
        case let .proxyDLLNotFound(detail):
            "MacTorqDI dinput8.dll not found (\(detail)). Build Windows/MacTorqDI first."
        case let .ioError(msg):
            "CrossOver file operation failed: \(msg)"
        }
    }
}

/// Status of a discovered CrossOver / Wine bottle.
public struct CrossOverBottle: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { url.path }
    public var name: String
    public var url: URL
    public var has64BitSystem32: Bool
    public var has32BitSyswow64: Bool
    public var proxyInstalled: Bool
    public var dllOverrideConfigured: Bool
    public var f1ExecutableURL: URL?

    public init(
        name: String,
        url: URL,
        has64BitSystem32: Bool,
        has32BitSyswow64: Bool,
        proxyInstalled: Bool,
        dllOverrideConfigured: Bool,
        f1ExecutableURL: URL? = nil
    ) {
        self.name = name
        self.url = url
        self.has64BitSystem32 = has64BitSystem32
        self.has32BitSyswow64 = has32BitSyswow64
        self.proxyInstalled = proxyInstalled
        self.dllOverrideConfigured = dllOverrideConfigured
        self.f1ExecutableURL = f1ExecutableURL
    }

    public var isReady: Bool { proxyInstalled && dllOverrideConfigured }
}

/// Discovers CrossOver bottles and installs/uninstalls the `MacTorqDI` `dinput8.dll` proxy and Wine registry overrides.
public final class CrossOverManager: @unchecked Sendable {
    public let bottlesDirectory: URL
    public let proxySearchDirectories: [URL]

    public static var defaultBottlesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CrossOver/Bottles", isDirectory: true)
    }

    public static var defaultProxySearchDirectories: [URL] {
        var urls: [URL] = []
        if let res = Bundle.main.resourceURL {
            urls.append(res.appendingPathComponent("MacTorqDI", isDirectory: true))
            urls.append(res)
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        urls.append(cwd.appendingPathComponent("Windows/MacTorqDI/build", isDirectory: true))
        let execDir = URL(fileURLWithPath: CommandLine.arguments.first ?? ".").deletingLastPathComponent()
        urls.append(execDir.appendingPathComponent("MacTorqDI", isDirectory: true))
        urls.append(execDir.appendingPathComponent("../../Windows/MacTorqDI/build", isDirectory: true))
        return urls
    }

    public init(
        bottlesDirectory: URL = CrossOverManager.defaultBottlesDirectory,
        proxySearchDirectories: [URL] = CrossOverManager.defaultProxySearchDirectories
    ) {
        self.bottlesDirectory = bottlesDirectory
        self.proxySearchDirectories = proxySearchDirectories
    }

    /// Scans `bottlesDirectory` and returns all valid Wine/CrossOver bottles.
    public func discoverBottles() -> [CrossOverBottle] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: bottlesDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var bottles: [CrossOverBottle] = []
        for url in entries {
            let driveC = url.appendingPathComponent("drive_c", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: driveC.path, isDirectory: &isDir), isDir.boolValue {
                bottles.append(inspectBottle(at: url))
            }
        }
        return bottles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Inspects a single bottle directory at `bottleURL`.
    public func inspectBottle(at bottleURL: URL) -> CrossOverBottle {
        let fm = FileManager.default
        let sys32 = bottleURL.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = bottleURL.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        let hasSys32 = fm.fileExists(atPath: sys32.path)
        let hasWow64 = fm.fileExists(atPath: syswow64.path)

        let sys32DLL = sys32.appendingPathComponent("dinput8.dll")
        let installed = Self.isMacTorqDLL(at: sys32DLL)

        let userReg = bottleURL.appendingPathComponent("user.reg")
        let regText = (try? String(contentsOf: userReg, encoding: .utf8)) ?? ""
        let hasOverride = Self.hasDinput8Override(in: regText)

        let f1Exe = Self.findF1Executable(in: bottleURL)

        return CrossOverBottle(
            name: bottleURL.lastPathComponent,
            url: bottleURL,
            has64BitSystem32: hasSys32,
            has32BitSyswow64: hasWow64,
            proxyInstalled: installed,
            dllOverrideConfigured: hasOverride,
            f1ExecutableURL: f1Exe
        )
    }

    /// Locates the built `x64/dinput8.dll` and optional `x86/dinput8.dll` binaries.
    public func locateProxyDLLs() -> (x64: URL?, x86: URL?) {
        let fm = FileManager.default
        var foundX64: URL?
        var foundX86: URL?
        for dir in proxySearchDirectories {
            let x64Candidate = dir.appendingPathComponent("x64/dinput8.dll")
            if foundX64 == nil, fm.fileExists(atPath: x64Candidate.path) {
                foundX64 = x64Candidate
            }
            let x86Candidate = dir.appendingPathComponent("x86/dinput8.dll")
            if foundX86 == nil, fm.fileExists(atPath: x86Candidate.path) {
                foundX86 = x86Candidate
            }
        }
        return (foundX64, foundX86)
    }

    /// Installs the `MacTorqDI` `dinput8.dll` into `bottle` (backing up original Wine DLLs) and updates `user.reg`.
    @discardableResult
    public func installProxy(into bottle: CrossOverBottle) throws -> CrossOverBottle {
        let fm = FileManager.default
        let driveC = bottle.url.appendingPathComponent("drive_c", isDirectory: true)
        guard fm.fileExists(atPath: driveC.path) else {
            throw CrossOverError.bottleNotFound(bottle.url.path)
        }

        let (x64URL, x86URL) = locateProxyDLLs()
        guard let x64 = x64URL else {
            let searched = proxySearchDirectories.map(\.path).joined(separator: ", ")
            throw CrossOverError.proxyDLLNotFound("x64/dinput8.dll not in [\(searched)]")
        }

        do {
            // 1. Install 64-bit proxy into drive_c/windows/system32
            let sys32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
            try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
            try Self.installDLLFile(source: x64, targetDirectory: sys32)

            // 2. Install 32-bit proxy into drive_c/windows/syswow64 if available
            let syswow64 = driveC.appendingPathComponent("windows/syswow64", isDirectory: true)
            if let x86 = x86URL, fm.fileExists(atPath: syswow64.path) {
                try Self.installDLLFile(source: x86, targetDirectory: syswow64)
            }

            // 3. If F1_25.exe directory is present, also place x64 dinput8.dll next to the game executable
            if let f1Exe = bottle.f1ExecutableURL {
                let gameDir = f1Exe.deletingLastPathComponent()
                if fm.fileExists(atPath: gameDir.path) {
                    try Self.installDLLFile(source: x64, targetDirectory: gameDir)
                }
            }

            // 4. Update user.reg with "dinput8"="native,builtin"
            let userReg = bottle.url.appendingPathComponent("user.reg")
            let existingReg = (try? String(contentsOf: userReg, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
            let updatedReg = Self.applyingDinput8Override(to: existingReg)
            try Data(updatedReg.utf8).write(to: userReg, options: .atomic)
        } catch let e as CrossOverError {
            throw e
        } catch {
            throw CrossOverError.ioError(error.localizedDescription)
        }

        logNotice(.crossover, "Installed MacTorqDI dinput8.dll proxy into bottle '\(bottle.name)'")
        return inspectBottle(at: bottle.url)
    }

    /// Removes the `MacTorqDI` proxy from `bottle`, restores `dinput8_orig.dll`, and cleans `user.reg`.
    @discardableResult
    public func uninstallProxy(from bottle: CrossOverBottle) throws -> CrossOverBottle {
        let fm = FileManager.default
        let driveC = bottle.url.appendingPathComponent("drive_c", isDirectory: true)
        guard fm.fileExists(atPath: driveC.path) else {
            throw CrossOverError.bottleNotFound(bottle.url.path)
        }

        do {
            let sys32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
            try Self.restoreDLLFile(in: sys32)

            let syswow64 = driveC.appendingPathComponent("windows/syswow64", isDirectory: true)
            if fm.fileExists(atPath: syswow64.path) {
                try Self.restoreDLLFile(in: syswow64)
            }

            if let f1Exe = bottle.f1ExecutableURL {
                try Self.restoreDLLFile(in: f1Exe.deletingLastPathComponent())
            }

            let userReg = bottle.url.appendingPathComponent("user.reg")
            if let existingReg = try? String(contentsOf: userReg, encoding: .utf8) {
                let cleaned = Self.removingDinput8Override(from: existingReg)
                try Data(cleaned.utf8).write(to: userReg, options: .atomic)
            }
        } catch {
            throw CrossOverError.ioError(error.localizedDescription)
        }

        logNotice(.crossover, "Removed MacTorqDI proxy from bottle '\(bottle.name)'")
        return inspectBottle(at: bottle.url)
    }

    // MARK: - Helpers

    /// Checks whether the file at `url` contains the `MacTorqDI` or `MTQB` signature.
    public static func isMacTorqDLL(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return false }
        let marker1 = Data("MacTorqDI".utf8)
        let marker2 = Data("MACTORQ_BRIDGE_PORT".utf8)
        return data.range(of: marker1) != nil || data.range(of: marker2) != nil
    }

    private static func installDLLFile(source: URL, targetDirectory: URL) throws {
        let fm = FileManager.default
        let dst = targetDirectory.appendingPathComponent("dinput8.dll")
        let backup = targetDirectory.appendingPathComponent("dinput8_orig.dll")

        if fm.fileExists(atPath: dst.path) {
            if !isMacTorqDLL(at: dst) {
                if fm.fileExists(atPath: backup.path) {
                    try fm.removeItem(at: backup)
                }
                try fm.moveItem(at: dst, to: backup)
            } else {
                try fm.removeItem(at: dst)
            }
        }
        try fm.copyItem(at: source, to: dst)
    }

    private static func restoreDLLFile(in targetDirectory: URL) throws {
        let fm = FileManager.default
        let dst = targetDirectory.appendingPathComponent("dinput8.dll")
        let backup = targetDirectory.appendingPathComponent("dinput8_orig.dll")

        if fm.fileExists(atPath: dst.path), isMacTorqDLL(at: dst) {
            try fm.removeItem(at: dst)
        }
        if fm.fileExists(atPath: backup.path) {
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
            try fm.moveItem(at: backup, to: dst)
        }
    }

    public static func hasDinput8Override(in regContent: String) -> Bool {
        let lines = regContent.components(separatedBy: .newlines)
        var inSection = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = line.localizedCaseInsensitiveContains("Software\\\\Wine\\\\DllOverrides")
                continue
            }
            if inSection {
                let normalized = line.replacingOccurrences(of: " ", with: "").lowercased()
                if normalized.hasPrefix("\"dinput8\"=\"native") || normalized.hasPrefix("\"*dinput8\"=\"native") {
                    return true
                }
            }
        }
        return false
    }

    public static func applyingDinput8Override(to regContent: String) -> String {
        if hasDinput8Override(in: regContent) {
            return regContent
        }
        var lines = regContent.components(separatedBy: "\n")
        for (idx, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.localizedCaseInsensitiveContains("Software\\\\Wine\\\\DllOverrides") {
                // Remove any existing dinput8 entry in this section before inserting
                var j = idx + 1
                while j < lines.count && !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                    let t = lines[j].trimmingCharacters(in: .whitespaces).lowercased()
                    if t.hasPrefix("\"dinput8\"=") || t.hasPrefix("\"*dinput8\"=") {
                        lines.remove(at: j)
                    } else {
                        j += 1
                    }
                }
                lines.insert("\"dinput8\"=\"native,builtin\"", at: idx + 1)
                return lines.joined(separator: "\n")
            }
        }
        // Section does not exist yet; append it
        var suffix = regContent
        if !suffix.hasSuffix("\n") { suffix.append("\n") }
        suffix.append("\n[Software\\\\Wine\\\\DllOverrides] 1700000000\n\"dinput8\"=\"native,builtin\"\n")
        return suffix
    }

    public static func removingDinput8Override(from regContent: String) -> String {
        var lines = regContent.components(separatedBy: "\n")
        var inSection = false
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = line.localizedCaseInsensitiveContains("Software\\\\Wine\\\\DllOverrides")
                i += 1
                continue
            }
            if inSection {
                let lower = line.lowercased()
                if lower.hasPrefix("\"dinput8\"=") || lower.hasPrefix("\"*dinput8\"=") {
                    lines.remove(at: i)
                    continue
                }
            }
            i += 1
        }
        return lines.joined(separator: "\n")
    }

    private static func findF1Executable(in bottleURL: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            "drive_c/Program Files (x86)/Steam/steamapps/common/F1 25/F1_25.exe",
            "drive_c/Program Files/Steam/steamapps/common/F1 25/F1_25.exe",
            "drive_c/Program Files/EA Games/F1 25/F1_25.exe",
            "drive_c/Program Files (x86)/EA Games/F1 25/F1_25.exe",
        ]
        for rel in candidates {
            let url = bottleURL.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }
}
