import Foundation

/// Force-feedback protocol family a wheel speaks over USB HID.
public enum FFBProtocolFamily: String, Codable, Sendable, CaseIterable {
    /// Logitech "classic" 7-byte slot protocol (G25/G27/G29/DFGT/DFP/Momo).
    case logitechClassic
    /// Logitech HID++ 2.0 force-feedback feature 0x8123 (G920/G923 Xbox/G PRO).
    case logitechHIDPP
    /// USB HID Physical Interface Device class (Moza, Simucube, Cammus, VRS, OpenFFBoard...).
    case hidPID
    /// Thrustmaster proprietary report-0x60 protocol (T300RS family, T248, TX, T-GT).
    case thrustmaster
    /// Fanatec proprietary protocol (CSL DD, GT DD Pro, ClubSport DD).
    case fanatec
    /// Input only, no force feedback.
    case none

    public var title: String {
        switch self {
        case .logitechClassic: "Logitech classic"
        case .logitechHIDPP: "Logitech HID++"
        case .hidPID: "USB HID PID"
        case .thrustmaster: "Thrustmaster"
        case .fanatec: "Fanatec"
        case .none: "None"
        }
    }
}

public enum DriveType: String, Codable, Sendable {
    case gear, belt, hybrid, directDrive

    public var title: String {
        switch self {
        case .gear: "Gear"
        case .belt: "Belt"
        case .hybrid: "Hybrid gear/belt"
        case .directDrive: "Direct drive"
        }
    }
}

/// Static description of a wheel base model (manufacturer specification).
public struct WheelModel: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var manufacturer: String
    public var name: String
    public var vendorID: UInt16
    /// All USB product IDs this model enumerates with in FFB-capable modes.
    public var productIDs: [UInt16]
    public var protocolFamily: FFBProtocolFamily
    public var driveType: DriveType
    /// Rated peak torque in newton-metres.
    public var maxTorqueNm: Double
    public var maxRotationDegrees: Double
    public var minRotationDegrees: Double
    /// Steering axis resolution reported over HID, in bits.
    public var reportedAxisBits: Int
    /// Physical encoder resolution (counts per revolution) when published; 0 if unknown.
    public var encoderCountsPerRevolution: Int
    public var hasRevLEDs: Bool
    public var supportsHardwareRange: Bool
    public var notes: String

    public init(id: String, manufacturer: String, name: String, vendorID: UInt16, productIDs: [UInt16],
                protocolFamily: FFBProtocolFamily, driveType: DriveType, maxTorqueNm: Double,
                maxRotationDegrees: Double, minRotationDegrees: Double = 40, reportedAxisBits: Int = 16,
                encoderCountsPerRevolution: Int = 0, hasRevLEDs: Bool = false, supportsHardwareRange: Bool = true,
                notes: String = "") {
        self.id = id
        self.manufacturer = manufacturer
        self.name = name
        self.vendorID = vendorID
        self.productIDs = productIDs
        self.protocolFamily = protocolFamily
        self.driveType = driveType
        self.maxTorqueNm = maxTorqueNm
        self.maxRotationDegrees = maxRotationDegrees
        self.minRotationDegrees = minRotationDegrees
        self.reportedAxisBits = reportedAxisBits
        self.encoderCountsPerRevolution = encoderCountsPerRevolution
        self.hasRevLEDs = hasRevLEDs
        self.supportsHardwareRange = supportsHardwareRange
        self.notes = notes
    }

    public var displayName: String { "\(manufacturer) \(name)" }

    public func matches(vendorID v: UInt16, productID p: UInt16) -> Bool {
        v == vendorID && productIDs.contains(p)
    }

    /// Fallback for unrecognised HID PID devices.
    public static func genericPID(vendorID: UInt16, productID: UInt16, name: String) -> WheelModel {
        WheelModel(id: "generic.pid", manufacturer: "Generic", name: name.isEmpty ? "HID PID wheel" : name,
                   vendorID: vendorID, productIDs: [productID], protocolFamily: .hidPID, driveType: .directDrive,
                   maxTorqueNm: 10, maxRotationDegrees: 1080, supportsHardwareRange: false,
                   notes: "Unrecognised device exposing USB HID PID force feedback.")
    }
}

/// Capabilities discovered at runtime from an attached device.
public struct WheelCapabilities: Sendable, Equatable {
    public var hasForceFeedback: Bool
    public var forceAxes: Int
    public var canSetRange: Bool
    public var maxRotationDegrees: Double
    public var minRotationDegrees: Double
    public var axisResolutionBits: Int
    public var hasLEDs: Bool
    /// Effect types the hardware can render natively (empty = host renders everything to constant force).
    public var hardwareEffects: Set<DIEffectType>
    /// Highest useful force update rate for this transport.
    public var maxUpdateRateHz: Double
    public var maxOutputReportSize: Int

    public init(hasForceFeedback: Bool = true, forceAxes: Int = 1, canSetRange: Bool = true,
                maxRotationDegrees: Double = 900, minRotationDegrees: Double = 40, axisResolutionBits: Int = 16,
                hasLEDs: Bool = false, hardwareEffects: Set<DIEffectType> = [], maxUpdateRateHz: Double = 500,
                maxOutputReportSize: Int = 0) {
        self.hasForceFeedback = hasForceFeedback
        self.forceAxes = forceAxes
        self.canSetRange = canSetRange
        self.maxRotationDegrees = maxRotationDegrees
        self.minRotationDegrees = minRotationDegrees
        self.axisResolutionBits = axisResolutionBits
        self.hasLEDs = hasLEDs
        self.hardwareEffects = hardwareEffects
        self.maxUpdateRateHz = maxUpdateRateHz
        self.maxOutputReportSize = maxOutputReportSize
    }
}
