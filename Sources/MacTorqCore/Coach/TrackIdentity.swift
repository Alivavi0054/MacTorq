import Foundation

/// The circuit the driver is on, resolved from whatever the sim sends: F1 a numeric
/// `trackID`, Assetto Corsa the track folder name (plus layout).
public struct TrackIdentity: Codable, Equatable, Hashable, Sendable {
    /// Stable key used to file laps and personal bests, e.g. `f1-25/silverstone`.
    public var key: String
    public var displayName: String
    public var lengthMeters: Float

    public init(key: String, displayName: String, lengthMeters: Float) {
        self.key = key
        self.displayName = displayName
        self.lengthMeters = lengthMeters
    }

    /// `nil` until the sim has said which track it is.
    public static func resolve(game: TelemetryGame, snapshot: TelemetrySnapshot) -> TrackIdentity? {
        let length = Float(snapshot.session.trackLength)
        switch game {
        case .f1_25:
            let id = Int(snapshot.session.trackID)
            guard id >= 0 else { return nil }
            let name = f1TrackNames[id] ?? "F1 Track \(id)"
            return TrackIdentity(key: "f1-25/\(slug(name))", displayName: name, lengthMeters: length)
        case .assettoCorsa:
            let raw = snapshot.session.trackName
            guard !raw.isEmpty else { return nil }
            return TrackIdentity(key: "assetto-corsa/\(slug(raw))", displayName: prettyACName(raw), lengthMeters: length)
        case .beamNG:
            return nil
        }
    }

    /// F1 25 UDP specification track IDs.
    public static let f1TrackNames: [Int: String] = [
        0: "Melbourne", 1: "Paul Ricard", 2: "Shanghai", 3: "Bahrain", 4: "Barcelona",
        5: "Monaco", 6: "Montréal", 7: "Silverstone", 8: "Hockenheim", 9: "Hungaroring",
        10: "Spa-Francorchamps", 11: "Monza", 12: "Singapore", 13: "Suzuka", 14: "Abu Dhabi",
        15: "Austin (COTA)", 16: "Interlagos", 17: "Red Bull Ring", 18: "Sochi", 19: "Mexico City",
        20: "Baku", 21: "Bahrain Short", 22: "Silverstone Short", 23: "Austin Short",
        24: "Suzuka Short", 25: "Hanoi", 26: "Zandvoort", 27: "Imola", 28: "Portimão",
        29: "Jeddah", 30: "Miami", 31: "Las Vegas", 32: "Losail", 39: "Silverstone Reverse",
        40: "Red Bull Ring Reverse", 41: "Zandvoort Reverse",
    ]

    static func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let parts = folded.lowercased().split { !$0.isLetter && !$0.isNumber }
        return parts.joined(separator: "-")
    }

    /// `ks_nordschleife/endurance` -> `Nordschleife (Endurance)`.
    static func prettyACName(_ raw: String) -> String {
        let pieces = raw.split(separator: "/", maxSplits: 1).map(String.init)
        func words(_ s: String) -> String {
            var t = s
            if t.hasPrefix("ks_") { t.removeFirst(3) }
            return t.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        guard pieces.count == 2, !pieces[1].isEmpty else { return words(pieces[0]) }
        return "\(words(pieces[0])) (\(words(pieces[1])))"
    }
}
