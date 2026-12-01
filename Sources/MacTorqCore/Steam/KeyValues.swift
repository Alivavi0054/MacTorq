import Foundation

/// Valve's text KeyValues format ("VDF"): the format of `appmanifest_*.acf`,
/// `libraryfolders.vdf`, `loginusers.vdf`, `config.vdf`, and SteamCMD's `app_info_print`.
///
///     "570"
///     {
///         "common"
///         {
///             "name"      "Dota 2"
///             "oslist"    "windows,macos,linux"
///         }
///     }
///
/// Keys are matched case-insensitively everywhere, because Valve itself is inconsistent
/// (`"installdir"` in one file, `"InstallDir"` in another). Order is preserved — launch
/// options are keyed `"0"`, `"1"`, … and their order is the order Steam offers them.
public indirect enum KeyValues: Equatable, Sendable {
    case value(String)
    case object([(key: String, value: KeyValues)])

    public static func == (lhs: KeyValues, rhs: KeyValues) -> Bool {
        switch (lhs, rhs) {
        case let (.value(a), .value(b)):
            return a == b
        case let (.object(a), .object(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default:
            return false
        }
    }

    // MARK: - Access

    /// The first child named `key`, ignoring case.
    public subscript(key: String) -> KeyValues? {
        guard case .object(let pairs) = self else { return nil }
        return pairs.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    /// Walks a path of keys, e.g. `kv[path: "config", "installdir"]`.
    public subscript(path keys: String...) -> KeyValues? {
        keys.reduce(Optional(self)) { node, key in node?[key] }
    }

    public var string: String? {
        if case .value(let s) = self { return s }
        return nil
    }

    public var int: Int? { string.flatMap { Int($0) } }

    /// Children in file order; empty for a value.
    public var children: [(key: String, value: KeyValues)] {
        if case .object(let pairs) = self { return pairs }
        return []
    }

    // MARK: - Parsing

    public enum ParseError: Error, Equatable {
        case unexpectedEnd
        case unexpectedToken(String)
    }

    /// Parses a document: a sequence of top-level `key value` / `key { … }` pairs.
    public static func parse(_ text: String) throws -> KeyValues {
        var tokenizer = Tokenizer(text)
        var pairs: [(String, KeyValues)] = []
        while let key = try tokenizer.next() {
            guard case .string(let name) = key else { throw ParseError.unexpectedToken("\(key)") }
            pairs.append((name, try parseValue(&tokenizer)))
        }
        return .object(pairs.map { (key: $0.0, value: $0.1) })
    }

    private static func parseValue(_ tokenizer: inout Tokenizer) throws -> KeyValues {
        guard let token = try tokenizer.next() else { throw ParseError.unexpectedEnd }
        switch token {
        case .string(let s):
            return .value(s)
        case .open:
            var pairs: [(key: String, value: KeyValues)] = []
            while true {
                guard let next = try tokenizer.next() else { throw ParseError.unexpectedEnd }
                switch next {
                case .close:
                    return .object(pairs)
                case .string(let key):
                    pairs.append((key, try parseValue(&tokenizer)))
                case .open:
                    throw ParseError.unexpectedToken("{")
                }
            }
        case .close:
            throw ParseError.unexpectedToken("}")
        }
    }

    enum Token: Equatable {
        case string(String)
        case open
        case close
    }

    struct Tokenizer {
        private let scalars: [Unicode.Scalar]
        private var index = 0

        init(_ text: String) {
            scalars = Array(text.unicodeScalars)
        }

        mutating func next() throws -> Token? {
            while index < scalars.count {
                let c = scalars[index]
                if CharacterSet.whitespacesAndNewlines.contains(c) {
                    index += 1
                } else if c == "/", index + 1 < scalars.count, scalars[index + 1] == "/" {
                    while index < scalars.count, scalars[index] != "\n" { index += 1 }
                } else if c == "[" {
                    // Platform conditionals such as `[$WIN32]` decorate a pair; they carry
                    // nothing MacTorq needs, so they are skipped.
                    while index < scalars.count, scalars[index] != "]" { index += 1 }
                    index += 1
                } else {
                    break
                }
            }
            guard index < scalars.count else { return nil }

            let c = scalars[index]
            if c == "{" { index += 1; return .open }
            if c == "}" { index += 1; return .close }

            var out = String.UnicodeScalarView()
            if c == "\"" {
                index += 1
                while index < scalars.count {
                    let ch = scalars[index]
                    if ch == "\\", index + 1 < scalars.count {
                        let escaped = scalars[index + 1]
                        // Only `\"` and `\\` are treated as escapes. Windows paths in app
                        // info may use single backslashes (`bin\tools\game.exe`), and reading
                        // `\t` or `\n` there as tab/newline would corrupt the path.
                        switch escaped {
                        case "\\": out.append("\\")
                        case "\"": out.append("\"")
                        default: out.append("\\"); out.append(escaped)
                        }
                        index += 2
                        continue
                    }
                    if ch == "\"" { index += 1; return .string(String(out)) }
                    out.append(ch)
                    index += 1
                }
                throw ParseError.unexpectedEnd
            }

            // Unquoted token: runs to whitespace or a brace.
            while index < scalars.count {
                let ch = scalars[index]
                if CharacterSet.whitespacesAndNewlines.contains(ch) || ch == "{" || ch == "}" || ch == "\"" { break }
                out.append(ch)
                index += 1
            }
            return .string(String(out))
        }
    }
}
