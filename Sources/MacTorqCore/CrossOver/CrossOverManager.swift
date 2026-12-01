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
    /// Whether `winebus` is configured to expose racing wheels in hidraw mode.
    /// Without this Wine silently drops the wheel (see `applyingWinebusHidraw`).
    public var wheelHidrawConfigured: Bool
    public var f1ExecutableURL: URL?

    public init(
        name: String,
        url: URL,
        has64BitSystem32: Bool,
        has32BitSyswow64: Bool,
        proxyInstalled: Bool,
        dllOverrideConfigured: Bool,
        wheelHidrawConfigured: Bool = false,
        f1ExecutableURL: URL? = nil
    ) {
        self.name = name
        self.url = url
        self.has64BitSystem32 = has64BitSystem32
        self.has32BitSyswow64 = has32BitSyswow64
        self.proxyInstalled = proxyInstalled
        self.dllOverrideConfigured = dllOverrideConfigured
        self.wheelHidrawConfigured = wheelHidrawConfigured
        self.f1ExecutableURL = f1ExecutableURL
    }

    public var isReady: Bool { proxyInstalled && dllOverrideConfigured && wheelHidrawConfigured }
}

/// Discovers CrossOver bottles and installs/uninstalls the `MacTorqDI` `dinput8.dll` proxy and Wine registry overrides.
public final class CrossOverManager: @unchecked Sendable {
    public static let customBottlesDirectoryDefaultsKey = "MacTorq.CustomBottlesDirectoryPath"

    private let explicitBaseDirectory: URL?
    private let customDirectoryLock: Locked<URL?>
    private let userDefaults: UserDefaults
    private let persistToUserDefaults: Bool
    public let proxySearchDirectories: [URL]

    /// Primary default CrossOver bottles directory (`~/Library/Application Support/CrossOver/Bottles`).
    public static var defaultBottlesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CrossOver/Bottles", isDirectory: true)
    }

    /// Secondary fallback CrossOver bottles directory (`~/Application Support/CrossOver/Bottles`).
    public static var secondaryBottlesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Application Support/CrossOver/Bottles", isDirectory: true)
    }

    /// Standard fallback search paths when no custom directory is configured.
    public static var fallbackBottlesDirectories: [URL] {
        [defaultBottlesDirectory, secondaryBottlesDirectory]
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
        bottlesDirectory: URL? = nil,
        customBottlesDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        proxySearchDirectories: [URL] = CrossOverManager.defaultProxySearchDirectories
    ) {
        self.explicitBaseDirectory = bottlesDirectory
        self.userDefaults = userDefaults
        self.persistToUserDefaults = (bottlesDirectory == nil)
        self.proxySearchDirectories = proxySearchDirectories

        if let customBottlesDirectory {
            self.customDirectoryLock = Locked(customBottlesDirectory)
            if persistToUserDefaults {
                userDefaults.set(customBottlesDirectory.path, forKey: Self.customBottlesDirectoryDefaultsKey)
            }
        } else if bottlesDirectory == nil,
                  let savedPath = userDefaults.string(forKey: Self.customBottlesDirectoryDefaultsKey),
                  !savedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (savedPath as NSString).expandingTildeInPath
            self.customDirectoryLock = Locked(URL(fileURLWithPath: expanded, isDirectory: true))
        } else {
            self.customDirectoryLock = Locked(nil)
        }
    }

    /// User-selected custom bottles directory, persisted in `UserDefaults` when non-nil.
    public var customBottlesDirectory: URL? {
        get { customDirectoryLock.value }
        set { setCustomBottlesDirectory(newValue) }
    }

    /// True when a user-configured custom bottles directory is active.
    public var hasCustomBottlesDirectory: Bool {
        customDirectoryLock.value != nil
    }

    /// Currently active primary search directory (custom path if set, otherwise default CrossOver path).
    public var bottlesDirectory: URL {
        if let custom = customDirectoryLock.value {
            return custom
        }
        if let explicitBaseDirectory {
            return explicitBaseDirectory
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: Self.defaultBottlesDirectory.path) {
            return Self.defaultBottlesDirectory
        }
        if fm.fileExists(atPath: Self.secondaryBottlesDirectory.path) {
            return Self.secondaryBottlesDirectory
        }
        return Self.defaultBottlesDirectory
    }

    /// Sets or clears the custom bottles directory and persists it to `UserDefaults`.
    public func setCustomBottlesDirectory(_ url: URL?) {
        let standardized = url?.standardizedFileURL
        customDirectoryLock.set(standardized)
        if persistToUserDefaults {
            if let path = standardized?.path, !path.isEmpty {
                userDefaults.set(path, forKey: Self.customBottlesDirectoryDefaultsKey)
                logInfo(.crossover, "Set custom CrossOver bottles folder to \(path)")
            } else {
                userDefaults.removeObject(forKey: Self.customBottlesDirectoryDefaultsKey)
                logInfo(.crossover, "Reset CrossOver bottles folder to default (\(Self.defaultBottlesDirectory.path))")
            }
        }
    }

    /// Clears any custom bottles path and reverts to the standard CrossOver bottles directories.
    public func resetBottlesDirectoryToDefault() {
        setCustomBottlesDirectory(nil)
    }

    /// Directories scanned by `discoverBottles()`.
    public var activeSearchDirectories: [URL] {
        if let custom = customDirectoryLock.value {
            return [custom]
        }
        if let explicitBaseDirectory {
            return [explicitBaseDirectory]
        }
        return Self.fallbackBottlesDirectories
    }

    /// Checks whether `url` is a valid Wine/CrossOver bottle root (contains `drive_c`, `c_drive`, or `system.reg`).
    public static func isValidBottleDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        for driveName in ["drive_c", "c_drive"] {
            var subDir: ObjCBool = false
            let candidate = url.appendingPathComponent(driveName, isDirectory: true)
            if fm.fileExists(atPath: candidate.path, isDirectory: &subDir), subDir.boolValue {
                return true
            }
        }
        let systemReg = url.appendingPathComponent("system.reg")
        if fm.fileExists(atPath: systemReg.path) {
            return true
        }
        return false
    }

    /// Resolves the Windows C: drive directory inside a bottle (`drive_c` or `c_drive`).
    public static func resolveDriveC(in bottleURL: URL) -> URL {
        let fm = FileManager.default
        let driveC = bottleURL.appendingPathComponent("drive_c", isDirectory: true)
        if fm.fileExists(atPath: driveC.path) {
            return driveC
        }
        let cDrive = bottleURL.appendingPathComponent("c_drive", isDirectory: true)
        if fm.fileExists(atPath: cDrive.path) {
            return cDrive
        }
        return driveC
    }

    /// Recursively scans `activeSearchDirectories` and returns all valid Wine/CrossOver bottles.
    public func discoverBottles() -> [CrossOverBottle] {
        let fm = FileManager.default
        var seenPaths = Set<String>()
        var bottles: [CrossOverBottle] = []

        func recordBottle(_ url: URL) {
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard seenPaths.insert(canonical).inserted else { return }
            bottles.append(inspectBottle(at: url))
        }

        for root in activeSearchDirectories {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            // If the selected folder itself is a Wine bottle, include it directly.
            if Self.isValidBottleDirectory(root) {
                recordBottle(root)
                continue
            }

            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                continue
            }

            while let item = enumerator.nextObject() as? URL {
                if enumerator.level > 4 {
                    enumerator.skipDescendants()
                    continue
                }
                let name = item.lastPathComponent.lowercased()
                if name == "drive_c" || name == "c_drive" || name == "dosdevices" || name == "windows" {
                    enumerator.skipDescendants()
                    continue
                }
                if Self.isValidBottleDirectory(item) {
                    recordBottle(item)
                    enumerator.skipDescendants()
                }
            }
        }

        return bottles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Inspects a single bottle directory at `bottleURL`.
    /// Cached inspections keyed by bottle path. Inspection reads and scans `system.reg`
    /// (~4.5 MB in a Steam prefix) and is reached from library scans, prefix discovery and the
    /// once-a-second checklist, so uncached it dominated MacTorq's CPU time while a game ran.
    private static let inspectionCache = Locked([String: (stamp: [Date], at: Date, bottle: CrossOverBottle)]())

    public func inspectBottle(at bottleURL: URL) -> CrossOverBottle {
        // Valid while none of the inputs changed; the age cap is a backstop for anything the
        // stamp does not cover (e.g. F1 25 being installed into a different library path).
        let driveC = Self.resolveDriveC(in: bottleURL)
        let stampPaths = [
            bottleURL.appendingPathComponent("user.reg"),
            bottleURL.appendingPathComponent("system.reg"),
            driveC.appendingPathComponent("windows/system32/dinput8.dll"),
            driveC.appendingPathComponent("Program Files (x86)/Steam/steamapps/common"),
        ]
        let stamp = stampPaths.map {
            ((try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date) ?? .distantPast
        }
        let key = bottleURL.standardizedFileURL.path
        if let hit = Self.inspectionCache.withLock({ $0[key] }),
           hit.stamp == stamp, Date().timeIntervalSince(hit.at) < 30 {
            return hit.bottle
        }
        let bottle = inspectBottleUncached(at: bottleURL)
        Self.inspectionCache.withLock { $0[key] = (stamp, Date(), bottle) }
        return bottle
    }

    private func inspectBottleUncached(at bottleURL: URL) -> CrossOverBottle {
        let fm = FileManager.default
        let driveC = Self.resolveDriveC(in: bottleURL)
        let sys32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
        let syswow64 = driveC.appendingPathComponent("windows/syswow64", isDirectory: true)
        let hasSys32 = fm.fileExists(atPath: sys32.path)
        let hasWow64 = fm.fileExists(atPath: syswow64.path)

        let sys32DLL = sys32.appendingPathComponent("dinput8.dll")
        let installed = Self.isMacTorqDLL(at: sys32DLL)

        let userReg = bottleURL.appendingPathComponent("user.reg")
        let regText = (try? String(contentsOf: userReg, encoding: .utf8)) ?? ""
        let hasOverride = Self.hasDinput8Override(in: regText)

        let systemReg = bottleURL.appendingPathComponent("system.reg")
        let systemRegText = (try? String(contentsOf: systemReg, encoding: .utf8)) ?? ""
        let hasHidraw = Self.hasWinebusHidraw(in: systemRegText, vidPids: Self.wheelHidrawVIDPIDs)

        let f1Exe = Self.findF1Executable(in: bottleURL)

        return CrossOverBottle(
            name: bottleURL.lastPathComponent,
            url: bottleURL,
            has64BitSystem32: hasSys32,
            has32BitSyswow64: hasWow64,
            proxyInstalled: installed,
            dllOverrideConfigured: hasOverride,
            wheelHidrawConfigured: hasHidraw,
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
        guard Self.isValidBottleDirectory(bottle.url) else {
            throw CrossOverError.bottleNotFound(bottle.url.path)
        }
        let driveC = Self.resolveDriveC(in: bottle.url)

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

            // 5. Enable winebus hidraw mode for racing wheels in system.reg. Without this
            //    Wine drops the wheel before DirectInput ever sees it, so the proxy has
            //    nothing to forward and the game shows no wheel at all.
            let systemReg = bottle.url.appendingPathComponent("system.reg")
            let existingSystemReg = (try? String(contentsOf: systemReg, encoding: .utf8))
                ?? "WINE REGISTRY Version 2\n"
            let updatedSystemReg = Self.applyingWinebusHidraw(
                to: existingSystemReg,
                vidPids: Self.wheelHidrawVIDPIDs
            )
            if updatedSystemReg != existingSystemReg {
                try Data(updatedSystemReg.utf8).write(to: systemReg, options: .atomic)
                logNotice(.crossover, """
                    Enabled winebus hidraw mode for \(Self.wheelHidrawVIDPIDs.count) wheel ID(s)                     in '\(bottle.name)' — restart the bottle (or quit CrossOver) for it to take effect
                    """)
            }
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
        guard Self.isValidBottleDirectory(bottle.url) else {
            throw CrossOverError.bottleNotFound(bottle.url.path)
        }
        let driveC = Self.resolveDriveC(in: bottle.url)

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

            let systemReg = bottle.url.appendingPathComponent("system.reg")
            if let existingSystemReg = try? String(contentsOf: systemReg, encoding: .utf8) {
                let cleaned = Self.removingWinebusHidraw(from: existingSystemReg)
                if cleaned != existingSystemReg {
                    try Data(cleaned.utf8).write(to: systemReg, options: .atomic)
                }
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

    /// Checks whether the file at `url` is a legacy official Torqer or `crossg29` shim.
    public static func isLegacyTorqerDLL(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return false }
        let markers = [
            Data("TORQER_DI_VERSION".utf8),
            Data("Torqer class factory".utf8),
            Data("crossg29".utf8),
        ]
        return markers.contains { data.range(of: $0) != nil }
    }

    private static func installDLLFile(source: URL, targetDirectory: URL) throws {
        let fm = FileManager.default
        let dst = targetDirectory.appendingPathComponent("dinput8.dll")
        let backup = targetDirectory.appendingPathComponent("dinput8_orig.dll")
        let legacyRealBackup = targetDirectory.appendingPathComponent("dinput8_real.dll")
        let legacyCrossG29Backup = targetDirectory.appendingPathComponent("dinput8.dll.crossg29-backup")

        // Remove any legacy crossg29 backup
        if fm.fileExists(atPath: legacyCrossG29Backup.path) {
            try? fm.removeItem(at: legacyCrossG29Backup)
        }

        // If the old official Torqer left `dinput8_real.dll` (the genuine Wine builtin DLL) and put its own shim in `dinput8_orig.dll` or `dinput8.dll`,
        // promote `dinput8_real.dll` to `dinput8_orig.dll` and delete the old Torqer shim.
        if fm.fileExists(atPath: legacyRealBackup.path) {
            if fm.fileExists(atPath: backup.path) {
                try fm.removeItem(at: backup)
            }
            try fm.moveItem(at: legacyRealBackup, to: backup)
        } else if fm.fileExists(atPath: backup.path), isLegacyTorqerDLL(at: backup) {
            try fm.removeItem(at: backup)
        }

        if fm.fileExists(atPath: dst.path) {
            if !isMacTorqDLL(at: dst) && !isLegacyTorqerDLL(at: dst) {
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
        let legacyRealBackup = targetDirectory.appendingPathComponent("dinput8_real.dll")
        let legacyCrossG29Backup = targetDirectory.appendingPathComponent("dinput8.dll.crossg29-backup")

        if fm.fileExists(atPath: legacyCrossG29Backup.path) {
            try? fm.removeItem(at: legacyCrossG29Backup)
        }
        if fm.fileExists(atPath: legacyRealBackup.path) {
            if fm.fileExists(atPath: backup.path) {
                try fm.removeItem(at: backup)
            }
            try fm.moveItem(at: legacyRealBackup, to: backup)
        } else if fm.fileExists(atPath: backup.path), isLegacyTorqerDLL(at: backup) {
            try fm.removeItem(at: backup)
        }

        if fm.fileExists(atPath: dst.path), (isMacTorqDLL(at: dst) || isLegacyTorqerDLL(at: dst)) {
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

    // MARK: - winebus hidraw configuration

    /// `VID:PID` pairs that `winebus` must expose in hidraw mode.
    ///
    /// Wine's macOS IOHID backend classifies a wheel as a "hidraw" device, and
    /// `winebus.sys` then *drops* it unless its `VID:PID` is listed in the service's
    /// `EnableHidraw` value — the device never reaches DirectInput at all. The symptom is
    /// `EnumDevices` returning `S_OK` with only "Wine Mouse" and "Wine Keyboard", which is
    /// exactly how a connected G29 ends up greyed out in F1 25's controller screen. Wine's
    /// own trace for the unconfigured case reads:
    ///
    ///     warn:hid:bus_main_thread ignoring hidraw device 046d:c24f with usages 0001:0004
    ///
    /// Listing every wheel MacTorq supports is intentional: hidraw mode is what preserves
    /// the full axis set and leaves force feedback to MacTorqDI rather than SDL's gamepad
    /// mapping. The value is a comma-separated list of uppercase `VID:PID` pairs.
    public static var wheelHidrawVIDPIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for model in WheelCatalog.all where model.vendorID != 0 {
            for productID in model.productIDs where productID != 0 {
                let key = String(format: "%04X:%04X", model.vendorID, productID)
                if seen.insert(key).inserted {
                    result.append(key)
                }
            }
        }
        return result.sorted()
    }

    /// Section header MacTorq creates when a prefix has no `winebus` service section at all.
    static let winebusSectionMarker = "System\\\\CurrentControlSet\\\\Services\\\\winebus"

    /// True when `line` is a `winebus` service section header under *any* control set.
    ///
    /// Wine prefixes do not agree on the name. CrossOver bottles materialise
    /// `[System\\CurrentControlSet\\Services\\winebus]`, while a prefix created by
    /// Sikarugir's `WSS-wineprefixcreate` writes `[System\\ControlSet001\\Services\\winebus]`
    /// — `CurrentControlSet` is a registry link that need not exist as literal text in the
    /// hive. Matching only `CurrentControlSet` silently appended a *new* section that Wine
    /// never reads, so `EnableHidraw` had no effect and the wheel stayed invisible to the
    /// game, which is the precise failure this whole mechanism exists to prevent.
    static func isWinebusSectionHeader(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // Headers carry a trailing modification timestamp —
        // `[System\\ControlSet001\\Services\\winebus] 1792993075` — so the key name has to be
        // read out from between the brackets rather than matched against the end of the line.
        guard trimmed.hasPrefix("["),
              let close = trimmed.firstIndex(of: "]") else {
            return false
        }
        let name = trimmed[trimmed.index(after: trimmed.startIndex)..<close].lowercased()
        guard name.hasSuffix("\\\\services\\\\winebus") else { return false }
        return name.hasPrefix("system\\\\currentcontrolset\\\\")
            || name.hasPrefix("system\\\\controlset")
    }

    /// Parses the existing `EnableHidraw` list out of a `system.reg` body.
    /// Union of `EnableHidraw` across every `winebus` section in the hive.
    ///
    /// A prefix can carry more than one control set; preserving entries from all of them
    /// means a user's or CrossOver's own additions are never dropped by a merge.
    static func existingWinebusHidraw(in regContent: String) -> [String] {
        var inSection = false
        var found: Set<String> = []
        for raw in regContent.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = isWinebusSectionHeader(line)
                continue
            }
            guard inSection else { continue }
            let normalized = line.replacingOccurrences(of: " ", with: "")
            guard normalized.lowercased().hasPrefix("\"enablehidraw\"=\"") else { continue }
            guard let open = normalized.range(of: "=\""),
                  let close = normalized.range(of: "\"", range: open.upperBound..<normalized.endIndex)
            else { continue }
            for pair in String(normalized[open.upperBound..<close.lowerBound]).components(separatedBy: ",") {
                let trimmed = pair.trimmingCharacters(in: .whitespaces).uppercased()
                if !trimmed.isEmpty { found.insert(trimmed) }
            }
        }
        return found.sorted()
    }

    /// True when every pair in `vidPids` is already present in `EnableHidraw`.
    public static func hasWinebusHidraw(in regContent: String, vidPids: [String]) -> Bool {
        guard !vidPids.isEmpty else { return true }
        let existing = Set(existingWinebusHidraw(in: regContent))
        return vidPids.allSatisfy { existing.contains($0.uppercased()) }
    }

    /// Returns `system.reg` with `vidPids` merged into `winebus`'s `EnableHidraw` value.
    /// Pairs already listed by the user (or by CrossOver) are preserved.
    /// Returns `regContent` with `vidPids` merged into `EnableHidraw` in **every** `winebus`
    /// service section present in the hive.
    ///
    /// Updating all of them rather than the first match is what makes this work across
    /// runtimes: a CrossOver bottle names the section `CurrentControlSet`, a Sikarugir prefix
    /// names it `ControlSet001`, and a prefix may contain both. Only when no `winebus`
    /// section exists at all is one appended.
    public static func applyingWinebusHidraw(to regContent: String, vidPids: [String]) -> String {
        guard !vidPids.isEmpty else { return regContent }
        let merged = Set(existingWinebusHidraw(in: regContent))
            .union(vidPids.map { $0.uppercased() })
            .sorted()
        let entry = "\"EnableHidraw\"=\"\(merged.joined(separator: ","))\""

        var lines = regContent.components(separatedBy: "\n")
        var sectionHeaderIndices: [Int] = []
        for (idx, raw) in lines.enumerated() where isWinebusSectionHeader(raw) {
            sectionHeaderIndices.append(idx)
        }

        guard !sectionHeaderIndices.isEmpty else {
            var suffix = regContent
            if !suffix.hasSuffix("\n") { suffix.append("\n") }
            suffix.append("\n[\(winebusSectionMarker)] 1700000000\n\(entry)\n")
            return suffix
        }

        // Rewrite from the bottom up so earlier indices stay valid as lines shift.
        for headerIndex in sectionHeaderIndices.reversed() {
            var j = headerIndex + 1
            while j < lines.count && !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                let t = lines[j].trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: " ", with: "").lowercased()
                if t.hasPrefix("\"enablehidraw\"=") {
                    lines.remove(at: j)
                } else {
                    j += 1
                }
            }
            lines.insert(entry, at: headerIndex + 1)
        }
        return lines.joined(separator: "\n")
    }

    /// Removes MacTorq's `EnableHidraw` entry from `winebus`.
    public static func removingWinebusHidraw(from regContent: String) -> String {
        var lines = regContent.components(separatedBy: "\n")
        var inSection = false
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = isWinebusSectionHeader(line)
                i += 1
                continue
            }
            if inSection {
                let t = line.replacingOccurrences(of: " ", with: "").lowercased()
                if t.hasPrefix("\"enablehidraw\"=") {
                    lines.remove(at: i)
                    continue
                }
            }
            i += 1
        }
        return lines.joined(separator: "\n")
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
        let driveC = resolveDriveC(in: bottleURL)
        let candidates = [
            "Program Files (x86)/Steam/steamapps/common/F1 25/F1_25.exe",
            "Program Files/Steam/steamapps/common/F1 25/F1_25.exe",
            "Program Files/EA Games/F1 25/F1_25.exe",
            "Program Files (x86)/EA Games/F1 25/F1_25.exe",
        ]
        for rel in candidates {
            let url = driveC.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }
}
