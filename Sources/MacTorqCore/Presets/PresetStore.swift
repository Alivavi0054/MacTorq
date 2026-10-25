import Foundation

public enum PresetError: Error, CustomStringConvertible, Equatable {
    case invalidJSON(String)
    case factoryReadOnly(String)
    case notFound(String)
    case io(String)

    public var description: String {
        switch self {
        case let .invalidJSON(m): "Invalid preset JSON: \(m)"
        case let .factoryReadOnly(id): "Factory preset '\(id)' cannot be modified; duplicate it first"
        case let .notFound(id): "Preset '\(id)' not found"
        case let .io(m): "Preset file error: \(m)"
        }
    }
}

/// JSON encoding/decoding for presets.
///
/// Decoding deep-merges the document over a fully populated default preset, so
/// files written by older versions (or edited by hand with keys omitted) load
/// with sensible defaults instead of failing.
public enum PresetCodec {
    public static func encode(_ preset: Preset) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(preset)
    }

    public static func decode(_ data: Data) throws -> Preset {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw PresetError.invalidJSON(error.localizedDescription)
        }
        guard let dict = object as? [String: Any] else { throw PresetError.invalidJSON("top level must be an object") }
        guard dict["id"] is String, dict["name"] is String else {
            throw PresetError.invalidJSON("'id' and 'name' are required strings")
        }
        let template = Preset(id: "", name: "", wheelModelID: "generic")
        let templateData = try JSONEncoder().encode(template)
        guard let base = try JSONSerialization.jsonObject(with: templateData) as? [String: Any] else {
            throw PresetError.invalidJSON("internal template error")
        }
        let merged = deepMerge(base, dict)
        let mergedData = try JSONSerialization.data(withJSONObject: merged)
        do {
            return try JSONDecoder().decode(Preset.self, from: mergedData)
        } catch let DecodingError.typeMismatch(_, ctx), let DecodingError.dataCorrupted(ctx) {
            let path = ctx.codingPath.map(\.stringValue).joined(separator: ".")
            throw PresetError.invalidJSON("\(path): \(ctx.debugDescription)")
        } catch let DecodingError.valueNotFound(_, ctx), let DecodingError.keyNotFound(_, ctx) {
            let path = ctx.codingPath.map(\.stringValue).joined(separator: ".")
            throw PresetError.invalidJSON("\(path): \(ctx.debugDescription)")
        }
    }

    static func deepMerge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in over {
            if let b = base[k] as? [String: Any], let o = v as? [String: Any] {
                out[k] = deepMerge(b, o)
            } else {
                out[k] = v
            }
        }
        return out
    }
}

/// Factory + user presets. User presets live as individual JSON files in
/// `~/Library/Application Support/MacTorq/Presets`.
public final class PresetStore: @unchecked Sendable {
    public let directory: URL
    private let state: Locked<[String: Preset]>

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacTorq/Presets", isDirectory: true)
    }

    public init(directory: URL = PresetStore.defaultDirectory, factory: [Preset] = FactoryPresets.all) {
        self.directory = directory
        var map: [String: Preset] = [:]
        for p in factory {
            var f = p.validated()
            f.isFactory = true
            map[f.id] = f
        }
        state = Locked(map)
        reloadUserPresets()
    }

    /// All presets sorted: factory first (by name), then user presets.
    public var all: [Preset] {
        state.value.values.sorted {
            if $0.isFactory != $1.isFactory { return $0.isFactory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public func preset(id: String) -> Preset? { state.value[id] }

    /// Presets tuned for `wheelModelID`, plus generic ones.
    public func presets(forWheel wheelModelID: String) -> [Preset] {
        all.filter { $0.wheelModelID == wheelModelID || $0.wheelModelID == "generic" }
    }

    /// Best default preset for a wheel model and game.
    public func defaultPreset(forWheel wheelModelID: String, game: String = "f1-25") -> Preset {
        let candidates = all
        return candidates.first { $0.isFactory && $0.wheelModelID == wheelModelID && $0.game == game }
            ?? candidates.first { $0.isFactory && $0.wheelModelID == wheelModelID }
            ?? candidates.first { $0.isFactory && $0.wheelModelID == "generic" && $0.game == game }
            ?? FactoryPresets.generic
    }

    @discardableResult
    public func reloadUserPresets() -> [String] {
        var errors: [String] = []
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var loaded: [String: Preset] = [:]
        for url in files where url.pathExtension.lowercased() == "json" {
            do {
                var p = try PresetCodec.decode(try Data(contentsOf: url)).validated()
                p.isFactory = false
                loaded[p.id] = p
            } catch {
                errors.append("\(url.lastPathComponent): \(error)")
                logWarning(.presets, "Skipping preset \(url.lastPathComponent): \(error)")
            }
        }
        state.withLock { map in
            for (k, v) in map where !v.isFactory { map.removeValue(forKey: k) }
            for (k, v) in loaded where map[k]?.isFactory != true { map[k] = v }
        }
        return errors
    }

    /// Saves (creates or replaces) a user preset.
    public func save(_ preset: Preset) throws {
        if state.value[preset.id]?.isFactory == true { throw PresetError.factoryReadOnly(preset.id) }
        var p = preset.validated()
        p.isFactory = false
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try PresetCodec.encode(p).write(to: fileURL(for: p.id), options: .atomic)
        } catch {
            throw PresetError.io(error.localizedDescription)
        }
        state.withLock { $0[p.id] = p }
    }

    public func delete(id: String) throws {
        guard let p = state.value[id] else { throw PresetError.notFound(id) }
        if p.isFactory { throw PresetError.factoryReadOnly(id) }
        try? FileManager.default.removeItem(at: fileURL(for: id))
        state.withLock { _ = $0.removeValue(forKey: id) }
    }

    /// Creates an editable copy of any preset.
    public func duplicate(id: String, newName: String? = nil) throws -> Preset {
        guard var p = state.value[id] else { throw PresetError.notFound(id) }
        p.id = Self.makeID(from: newName ?? "\(p.name) Copy", existing: Set(state.value.keys))
        p.name = newName ?? "\(p.name) Copy"
        p.isFactory = false
        try save(p)
        return p
    }

    /// Imports a preset file; assigns a fresh id if it collides with a factory preset.
    public func importPreset(from url: URL) throws -> Preset {
        var p = try PresetCodec.decode(try Data(contentsOf: url))
        if state.value[p.id]?.isFactory == true {
            p.id = Self.makeID(from: p.name, existing: Set(state.value.keys))
        }
        try save(p)
        return p
    }

    public func export(id: String, to url: URL) throws {
        guard let p = state.value[id] else { throw PresetError.notFound(id) }
        try PresetCodec.encode(p).write(to: url, options: .atomic)
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent("\(Self.sanitize(id)).json")
    }

    static func sanitize(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = s.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "preset" : collapsed
    }

    static func makeID(from name: String, existing: Set<String>) -> String {
        let base = "user-" + sanitize(name)
        var candidate = base
        var n = 2
        while existing.contains(candidate) {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }
}
