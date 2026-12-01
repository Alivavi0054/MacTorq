import Foundation

/// Modular telemetry parser plugin: decodes one sim's wire format and merges it into the
/// shared `TelemetryState`, which `HapticsEngine` and `DrivingCoachSession` both read from.
///
/// Games with no parser (`sourceType == .none`) still get full 500 Hz force feedback — that
/// path runs entirely through the `MacTorqDI` DirectInput 8 proxy and never touches this
/// protocol. A plugin only adds the *telemetry-driven* haptic layers (SAT, kerbs, ABS,
/// wheelspin, …) and the coach's lap analysis on top.
///
/// Adding a sim means conforming a new type and registering it; nothing else changes.
public protocol TelemetryParserPlugin: Sendable {
    var id: String { get }
    var displayName: String { get }
    var sourceType: TelemetrySourceType { get }

    /// Whether this plugin can drive the telemetry haptic layers (false for the DirectInput-only stub).
    var supportsTelemetryHaptics: Bool { get }

    /// UDP port this sim streams on, or `nil` when the transport is not a datagram socket
    /// (Assetto Corsa publishes a shared-memory page instead).
    var defaultUDPPort: UInt16? { get }

    /// Decodes one payload and merges it into `state`.
    ///
    /// Returns `true` when the payload belonged to this plugin. Throwing and returning
    /// `false` are deliberately different: a throw means "mine, but malformed" and is worth
    /// logging, while `false` means "not mine, try the next plugin". Collapsing the two is
    /// what lets a corrupt F1 datagram get silently reinterpreted as BeamNG OutGauge.
    func ingest(
        payload: UnsafeRawBufferPointer,
        into state: TelemetryState,
        nowNs: UInt64
    ) throws -> Bool
}

extension TelemetryParserPlugin {
    /// `Data` convenience for callers that are not already holding a raw buffer.
    public func ingest(
        data: Data,
        into state: TelemetryState,
        nowNs: UInt64 = MonotonicClock.nanoseconds()
    ) throws -> Bool {
        try data.withUnsafeBytes { try ingest(payload: $0, into: state, nowNs: nowNs) }
    }
}

/// EA SPORTS F1 23/24/25 UDP telemetry (`:20777`, packet formats 2023–2030).
public struct F1TelemetryParserPlugin: TelemetryParserPlugin {
    public let id = "f1-udp"
    public let displayName = "EA SPORTS F1 25 UDP Parser"
    public let sourceType: TelemetrySourceType = .f1
    public let supportsTelemetryHaptics = true
    public let defaultUDPPort: UInt16? = F1TelemetryParser.defaultPort

    public init() {}

    public func ingest(
        payload: UnsafeRawBufferPointer,
        into state: TelemetryState,
        nowNs: UInt64
    ) throws -> Bool {
        // Cheap header sniff first so a BeamNG packet is rejected without throwing.
        guard F1TelemetryParser.looksLikeF1Datagram(payload) else { return false }
        let packet = try F1TelemetryParser.parse(payload)
        state.ingest(packet, nowNs: nowNs)
        return true
    }
}

/// Assetto Corsa / Assetto Corsa Competizione `acpmf_physics` shared-memory page.
///
/// Not a datagram source: `AssettoCorsaSharedMemoryReader` maps the page and polls it, and
/// hands the page bytes here. `defaultUDPPort` is `nil` for exactly that reason.
public struct AssettoCorsaTelemetryParserPlugin: TelemetryParserPlugin {
    public let id = "ac-shm"
    public let displayName = "Assetto Corsa / ACC Shared Memory Parser"
    public let sourceType: TelemetrySourceType = .ac
    public let supportsTelemetryHaptics = true
    public let defaultUDPPort: UInt16? = nil

    public init() {}

    public func ingest(
        payload: UnsafeRawBufferPointer,
        into state: TelemetryState,
        nowNs: UInt64
    ) throws -> Bool {
        guard payload.count >= ACPhysicsPage.minimumByteSize else { return false }
        let physics = try AssettoCorsaTelemetryParser.parsePhysics(payload)
        state.ingestAssettoCorsa(physics: physics, nowNs: nowNs)
        return true
    }
}

/// BeamNG.drive MotionSim (`BNG1`, `:4444`) and OutGauge (`:4445`) UDP telemetry.
public struct BeamNGTelemetryParserPlugin: TelemetryParserPlugin {
    public let id = "beamng-udp"
    public let displayName = "BeamNG.drive MotionSim & OutGauge Parser"
    public let sourceType: TelemetrySourceType = .beamng
    public let supportsTelemetryHaptics = true
    public let defaultUDPPort: UInt16? = BeamNGTelemetryParser.defaultPort

    public init() {}

    public func ingest(
        payload: UnsafeRawBufferPointer,
        into state: TelemetryState,
        nowNs: UInt64
    ) throws -> Bool {
        let packet = try BeamNGTelemetryParser.parse(payload)
        state.ingestBeamNG(packet, nowNs: nowNs)
        return true
    }
}

/// Stub for titles with no telemetry parser (rFactor 2, Automobilista 2, DiRT Rally 2.0).
///
/// These still receive native 500 Hz force feedback through the `MacTorqDI` proxy; this
/// plugin exists so `plugin(for:)` is total and the UI can name the mode honestly rather
/// than implying telemetry is being decoded.
public struct DirectInputOnlyTelemetryPlugin: TelemetryParserPlugin {
    public let id = "none-directinput-only"
    public let displayName = "DirectInput 8 Native FFB Only (No Telemetry Parser)"
    public let sourceType: TelemetrySourceType = .none
    public let supportsTelemetryHaptics = false
    public let defaultUDPPort: UInt16? = nil

    public init() {}

    public func ingest(
        payload: UnsafeRawBufferPointer,
        into state: TelemetryState,
        nowNs: UInt64
    ) throws -> Bool {
        false
    }
}

/// Thread-safe registry of `TelemetryParserPlugin` implementations.
public final class TelemetryPluginRegistry: @unchecked Sendable {

    public static let shared = TelemetryPluginRegistry()

    private struct State: Sendable {
        var pluginsByID: [String: any TelemetryParserPlugin] = [:]
        var orderedIDs: [String] = []
    }
    private let state = Locked(State())

    public init(registerBuiltins: Bool = true) {
        if registerBuiltins {
            register(F1TelemetryParserPlugin())
            register(AssettoCorsaTelemetryParserPlugin())
            register(BeamNGTelemetryParserPlugin())
            register(DirectInputOnlyTelemetryPlugin())
        }
    }

    public func register(_ plugin: any TelemetryParserPlugin) {
        state.withLock {
            if $0.pluginsByID[plugin.id] == nil {
                $0.orderedIDs.append(plugin.id)
            }
            $0.pluginsByID[plugin.id] = plugin
        }
    }

    public func allPlugins() -> [any TelemetryParserPlugin] {
        state.withLock { s in s.orderedIDs.compactMap { s.pluginsByID[$0] } }
    }

    /// Plugin handling `source`, falling back to the DirectInput-only stub so this is total.
    public func plugin(for source: TelemetrySourceType) -> any TelemetryParserPlugin {
        let match: (any TelemetryParserPlugin)? = state.withLock { s in
            for id in s.orderedIDs {
                if let p = s.pluginsByID[id], p.sourceType == source { return p }
            }
            return nil
        }
        return match ?? DirectInputOnlyTelemetryPlugin()
    }

    public func plugin(withID id: String) -> (any TelemetryParserPlugin)? {
        state.withLock { $0.pluginsByID[id] }
    }

    /// Routes one payload to the plugin for `preferredSource`, returning the plugin that
    /// consumed it, or `nil` if none did.
    ///
    /// Only the preferred source is tried. Probing every plugin in turn is what lets a
    /// truncated F1 datagram land in BeamNG's decoder and produce garbage steering force,
    /// which `EngineAndDriverTests` pins against; the active game is always known here, so
    /// guessing buys nothing.
    @discardableResult
    public func ingest(
        payload: UnsafeRawBufferPointer,
        preferredSource: TelemetrySourceType,
        into telemetryState: TelemetryState,
        nowNs: UInt64 = MonotonicClock.nanoseconds()
    ) -> (any TelemetryParserPlugin)? {
        guard preferredSource != .none else { return nil }
        let active = plugin(for: preferredSource)
        do {
            return try active.ingest(payload: payload, into: telemetryState, nowNs: nowNs) ? active : nil
        } catch {
            logDebug(.telemetry, "\(active.displayName) rejected a \(payload.count)-byte payload: \(error)")
            return nil
        }
    }
}
