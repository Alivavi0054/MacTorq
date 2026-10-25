import Foundation

/// Known wheel bases. Product IDs come from public sources (Linux `hid-lg4ff`,
/// `hid-tmff2`, vendor documentation and community device lists). Entries with an
/// empty `productIDs` list match every product of that vendor and are only used
/// when no exact match exists — new firmware revisions often change PIDs.
///
/// Protocol support in this build:
/// - `.logitechClassic` and `.hidPID` have drivers (`LogitechClassicDriver`, `HIDPIDDriver`).
/// - `.logitechHIDPP`, `.thrustmaster`, `.fanatec` are recognised and reported in the UI,
///   but have no driver yet; they run in input-only mode.
public enum WheelCatalog {
    public static let logitechVID: UInt16 = 0x046D
    public static let thrustmasterVID: UInt16 = 0x044F
    public static let fanatecVID: UInt16 = 0x0EB7
    public static let mozaVID: UInt16 = 0x346E
    public static let simucubeVID: UInt16 = 0x16D0
    public static let cammusVID: UInt16 = 0x3416
    public static let asetekVID: UInt16 = 0x2433
    public static let openFFBoardVID: UInt16 = 0x1209
    public static let stmVID: UInt16 = 0x0483 // VRS, Simagic and other STM32-based bases

    /// Logitech "Driving Force EX" compatibility PID every classic Logitech wheel boots into
    /// until it receives its native-mode switch command.
    public static let logitechCompatibilityPID: UInt16 = 0xC294

    public static let all: [WheelModel] = [
        // MARK: Logitech classic protocol
        WheelModel(id: "logitech.g29", manufacturer: "Logitech", name: "G29", vendorID: logitechVID,
                   productIDs: [0xC24F, 0xC260], protocolFamily: .logitechClassic, driveType: .gear,
                   maxTorqueNm: 2.1, maxRotationDegrees: 900, reportedAxisBits: 16, hasRevLEDs: true,
                   notes: "Set the mode switch to PS4 for PC use."),
        WheelModel(id: "logitech.g27", manufacturer: "Logitech", name: "G27", vendorID: logitechVID,
                   productIDs: [0xC29B], protocolFamily: .logitechClassic, driveType: .gear,
                   maxTorqueNm: 2.5, maxRotationDegrees: 900, reportedAxisBits: 14, hasRevLEDs: true),
        WheelModel(id: "logitech.g25", manufacturer: "Logitech", name: "G25", vendorID: logitechVID,
                   productIDs: [0xC299], protocolFamily: .logitechClassic, driveType: .gear,
                   maxTorqueNm: 2.5, maxRotationDegrees: 900, reportedAxisBits: 14),
        WheelModel(id: "logitech.dfgt", manufacturer: "Logitech", name: "Driving Force GT", vendorID: logitechVID,
                   productIDs: [0xC29A], protocolFamily: .logitechClassic, driveType: .gear,
                   maxTorqueNm: 2.0, maxRotationDegrees: 900, reportedAxisBits: 14),
        WheelModel(id: "logitech.dfp", manufacturer: "Logitech", name: "Driving Force Pro", vendorID: logitechVID,
                   productIDs: [0xC298], protocolFamily: .logitechClassic, driveType: .gear,
                   maxTorqueNm: 2.0, maxRotationDegrees: 900, reportedAxisBits: 14, supportsHardwareRange: false,
                   notes: "Range is emulated with a software end stop."),

        // MARK: Logitech HID++ (recognised, no driver yet)
        WheelModel(id: "logitech.g920", manufacturer: "Logitech", name: "G920", vendorID: logitechVID,
                   productIDs: [0xC262], protocolFamily: .logitechHIDPP, driveType: .gear,
                   maxTorqueNm: 2.2, maxRotationDegrees: 900, hasRevLEDs: true),
        WheelModel(id: "logitech.g923", manufacturer: "Logitech", name: "G923", vendorID: logitechVID,
                   productIDs: [0xC266, 0xC267, 0xC26D, 0xC26E], protocolFamily: .logitechHIDPP, driveType: .gear,
                   maxTorqueNm: 2.2, maxRotationDegrees: 900, hasRevLEDs: true),
        WheelModel(id: "logitech.gpro", manufacturer: "Logitech", name: "G PRO Racing Wheel", vendorID: logitechVID,
                   productIDs: [0xC268, 0xC272], protocolFamily: .logitechHIDPP, driveType: .directDrive,
                   maxTorqueNm: 11, maxRotationDegrees: 1080, hasRevLEDs: true),

        // MARK: Thrustmaster (recognised, no driver yet)
        WheelModel(id: "thrustmaster.t300rs", manufacturer: "Thrustmaster", name: "T300 RS", vendorID: thrustmasterVID,
                   productIDs: [0xB66E, 0xB66F, 0xB66D], protocolFamily: .thrustmaster, driveType: .belt,
                   maxTorqueNm: 3.9, maxRotationDegrees: 1080),
        WheelModel(id: "thrustmaster.t248", manufacturer: "Thrustmaster", name: "T248", vendorID: thrustmasterVID,
                   productIDs: [0xB696], protocolFamily: .thrustmaster, driveType: .hybrid,
                   maxTorqueNm: 3.5, maxRotationDegrees: 900),
        WheelModel(id: "thrustmaster.tx", manufacturer: "Thrustmaster", name: "TX", vendorID: thrustmasterVID,
                   productIDs: [0xB669], protocolFamily: .thrustmaster, driveType: .belt,
                   maxTorqueNm: 3.9, maxRotationDegrees: 900),
        WheelModel(id: "thrustmaster.tgt2", manufacturer: "Thrustmaster", name: "T-GT II", vendorID: thrustmasterVID,
                   productIDs: [0xB692], protocolFamily: .thrustmaster, driveType: .belt,
                   maxTorqueNm: 6, maxRotationDegrees: 1080),

        // MARK: Fanatec (recognised, no driver yet)
        WheelModel(id: "fanatec.csl-dd", manufacturer: "Fanatec", name: "CSL DD / GT DD Pro", vendorID: fanatecVID,
                   productIDs: [0x0020, 0x0024], protocolFamily: .fanatec, driveType: .directDrive,
                   maxTorqueNm: 8, maxRotationDegrees: 2520, hasRevLEDs: true),
        WheelModel(id: "fanatec.clubsport-dd", manufacturer: "Fanatec", name: "ClubSport DD", vendorID: fanatecVID,
                   productIDs: [0x01E9], protocolFamily: .fanatec, driveType: .directDrive,
                   maxTorqueNm: 15, maxRotationDegrees: 2520, hasRevLEDs: true),

        // MARK: USB HID PID direct drives
        WheelModel(id: "moza.r3", manufacturer: "Moza", name: "R3", vendorID: mozaVID, productIDs: [0x0005],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 3.9, maxRotationDegrees: 2000,
                   supportsHardwareRange: false),
        WheelModel(id: "moza.r5", manufacturer: "Moza", name: "R5", vendorID: mozaVID, productIDs: [0x0004],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 5.5, maxRotationDegrees: 2000,
                   supportsHardwareRange: false),
        WheelModel(id: "moza.r9", manufacturer: "Moza", name: "R9", vendorID: mozaVID, productIDs: [0x0002, 0x0012],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 9, maxRotationDegrees: 2000,
                   supportsHardwareRange: false),
        WheelModel(id: "moza.r12", manufacturer: "Moza", name: "R12", vendorID: mozaVID, productIDs: [0x0006],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 12, maxRotationDegrees: 2000,
                   supportsHardwareRange: false),
        WheelModel(id: "moza.r16-r21", manufacturer: "Moza", name: "R16 / R21", vendorID: mozaVID,
                   productIDs: [0x0000, 0x0010], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 21,
                   maxRotationDegrees: 2000, supportsHardwareRange: false),
        WheelModel(id: "moza.generic", manufacturer: "Moza", name: "wheel base", vendorID: mozaVID, productIDs: [],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 9, maxRotationDegrees: 2000,
                   supportsHardwareRange: false, notes: "Unlisted Moza base; set rotation in Moza Pit House."),
        WheelModel(id: "simucube.2-sport", manufacturer: "Simucube", name: "2 Sport", vendorID: simucubeVID,
                   productIDs: [0x0D5A], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 17,
                   maxRotationDegrees: 3600, supportsHardwareRange: false),
        WheelModel(id: "simucube.2-pro", manufacturer: "Simucube", name: "2 Pro", vendorID: simucubeVID,
                   productIDs: [0x0D61], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 25,
                   maxRotationDegrees: 3600, supportsHardwareRange: false),
        WheelModel(id: "simucube.2-ultimate", manufacturer: "Simucube", name: "2 Ultimate", vendorID: simucubeVID,
                   productIDs: [0x0D60], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 32,
                   maxRotationDegrees: 3600, supportsHardwareRange: false),
        WheelModel(id: "cammus.c5", manufacturer: "Cammus", name: "C5", vendorID: cammusVID, productIDs: [0x0301],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 5, maxRotationDegrees: 1080,
                   supportsHardwareRange: false),
        WheelModel(id: "cammus.c12", manufacturer: "Cammus", name: "C12", vendorID: cammusVID, productIDs: [0x0302],
                   protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 12, maxRotationDegrees: 1080,
                   supportsHardwareRange: false),
        WheelModel(id: "asetek.invicta", manufacturer: "Asetek", name: "Invicta", vendorID: asetekVID,
                   productIDs: [0xF300], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 27,
                   maxRotationDegrees: 2520, supportsHardwareRange: false),
        WheelModel(id: "asetek.forte", manufacturer: "Asetek", name: "Forte", vendorID: asetekVID,
                   productIDs: [0xF301], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 18,
                   maxRotationDegrees: 2520, supportsHardwareRange: false),
        WheelModel(id: "asetek.la-prima", manufacturer: "Asetek", name: "La Prima", vendorID: asetekVID,
                   productIDs: [0xF303], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 12,
                   maxRotationDegrees: 2520, supportsHardwareRange: false),
        WheelModel(id: "vrs.dfp", manufacturer: "VRS", name: "DirectForce Pro", vendorID: stmVID,
                   productIDs: [0xA355], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 20,
                   maxRotationDegrees: 2520, supportsHardwareRange: false),
        WheelModel(id: "openffboard", manufacturer: "OpenFFBoard", name: "OpenFFBoard", vendorID: openFFBoardVID,
                   productIDs: [0xFFB0], protocolFamily: .hidPID, driveType: .directDrive, maxTorqueNm: 20,
                   maxRotationDegrees: 2520, supportsHardwareRange: false),
    ]

    /// Exact (vendor, product) match first, then a vendor-wide entry.
    public static func model(vendorID: UInt16, productID: UInt16) -> WheelModel? {
        all.first { $0.matches(vendorID: vendorID, productID: productID) }
            ?? all.first { $0.vendorID == vendorID && $0.productIDs.isEmpty }
    }

    public static func model(id: String) -> WheelModel? { all.first { $0.id == id } }

    /// Whether a protocol family has a driver in this build.
    public static func hasDriver(_ family: FFBProtocolFamily) -> Bool {
        switch family {
        case .logitechClassic, .hidPID: true
        case .logitechHIDPP, .thrustmaster, .fanatec, .none: false
        }
    }

    /// Simulated wheel used by the demo mode, tests and `mactorqctl run --simulate`.
    public static let simulated = WheelModel(
        id: "simulated", manufacturer: "MacTorq", name: "Simulated wheel", vendorID: 0, productIDs: [0],
        protocolFamily: .none, driveType: .directDrive, maxTorqueNm: 10, maxRotationDegrees: 1080,
        hasRevLEDs: true, notes: "Software wheel with an inertia/damping model; no hardware required.")
}
