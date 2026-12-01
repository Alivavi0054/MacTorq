import Foundation

/// USB HID Usage Pages and Usages relevant to racing wheels and Physical Interface Devices (PID).
public enum HIDUsage {
    public static let pageGenericDesktop: UInt32 = 0x01
    public static let pageSimulation: UInt32 = 0x02
    public static let pageLEDs: UInt32 = 0x08
    public static let pageButton: UInt32 = 0x09
    public static let pagePID: UInt32 = 0x0F

    // Generic Desktop (0x01)
    public static let gdJoystick: UInt32 = 0x04
    public static let gdGamePad: UInt32 = 0x05
    public static let gdMultiAxisController: UInt32 = 0x08
    public static let gdX: UInt32 = 0x30
    public static let gdY: UInt32 = 0x31
    public static let gdZ: UInt32 = 0x32
    public static let gdRx: UInt32 = 0x33
    public static let gdRy: UInt32 = 0x34
    public static let gdRz: UInt32 = 0x35
    public static let gdSlider: UInt32 = 0x36
    public static let gdDial: UInt32 = 0x37
    public static let gdWheel: UInt32 = 0x38

    // Simulation Controls (0x02)
    public static let simAutomobileSimulationDevice: UInt32 = 0x02
    public static let simAccelerator: UInt32 = 0xBB
    public static let simBrake: UInt32 = 0xC4
    public static let simClutch: UInt32 = 0xC6
    public static let simSteering: UInt32 = 0xC8

    // Physical Interface Device (0x0F)
    public static let pidPhysicalInterfaceDevice: UInt32 = 0x01
    public static let pidSetEffectReport: UInt32 = 0x21
    public static let pidSetEnvelopeReport: UInt32 = 0x22
    public static let pidSetConditionReport: UInt32 = 0x23
    public static let pidSetPeriodicReport: UInt32 = 0x24
    public static let pidSetConstantForceReport: UInt32 = 0x25
    public static let pidSetRampForceReport: UInt32 = 0x26
    public static let pidEffectBlockIndex: UInt32 = 0x22
    public static let pidEffectType: UInt32 = 0x25
    public static let pidDuration: UInt32 = 0x50
    public static let pidSamplePeriod: UInt32 = 0x51
    public static let pidGain: UInt32 = 0x52
    public static let pidTriggerButton: UInt32 = 0x53
    public static let pidAxesEnable: UInt32 = 0x55
    public static let pidDirectionEnable: UInt32 = 0x56
    public static let pidDirection: UInt32 = 0x57
    public static let pidStartDelay: UInt32 = 0xA7
    public static let pidMagnitude: UInt32 = 0x70
    public static let pidEffectOperationReport: UInt32 = 0x77
    public static let pidEffectOperation: UInt32 = 0x78
    public static let pidOpEffectStart: UInt32 = 0x79
    public static let pidOpEffectStartSolo: UInt32 = 0x7A
    public static let pidOpEffectStop: UInt32 = 0x7B
    public static let pidLoopCount: UInt32 = 0x7C
    public static let pidDeviceGainReport: UInt32 = 0x7D
    public static let pidDeviceGain: UInt32 = 0x7E
    public static let pidBlockLoadReport: UInt32 = 0x89
    public static let pidBlockFreeReport: UInt32 = 0x90
    public static let pidDeviceControlReport: UInt32 = 0x95
    public static let pidDeviceControl: UInt32 = 0x96
    public static let pidEnableActuators: UInt32 = 0x97
    public static let pidDisableActuators: UInt32 = 0x98
    public static let pidStopAllEffects: UInt32 = 0x99
    public static let pidDeviceReset: UInt32 = 0x9A
    public static let pidDevicePause: UInt32 = 0x9B
    public static let pidDeviceContinue: UInt32 = 0x9C
    public static let pidCreateNewEffectReport: UInt32 = 0xAB
}

/// Discovered report IDs and input element layout for a USB HID wheel (especially HID PID devices).
public struct HIDPIDDescriptorLayout: Sendable, Equatable {
    public var hasPIDForceFeedback: Bool = false

    public var setEffectReportID: UInt8 = 0x01
    public var setEnvelopeReportID: UInt8?
    public var setConditionReportID: UInt8?
    public var setPeriodicReportID: UInt8?
    public var setConstantForceReportID: UInt8 = 0x05
    public var effectOperationReportID: UInt8 = 0x0A
    public var blockFreeReportID: UInt8 = 0x0B
    public var deviceControlReportID: UInt8 = 0x0C
    public var deviceGainReportID: UInt8 = 0x0D
    public var createNewEffectReportID: UInt8 = 0x01
    public var blockLoadReportID: UInt8 = 0x02

    /// Constant force magnitude range from the descriptor ( typically -10000...10000 ).
    public var constantForceLogicalMin: Int = -10_000
    public var constantForceLogicalMax: Int = 10_000

    public var steeringElement: HIDElementInfo?
    public var throttleElement: HIDElementInfo?
    public var brakeElement: HIDElementInfo?
    public var clutchElement: HIDElementInfo?
    public var buttonElements: [HIDElementInfo] = []

    // Explicit axis element slots by HID usage for profile / custom remapping
    public var axisX: HIDElementInfo?
    public var axisSecondaryX: HIDElementInfo?
    public var axisY: HIDElementInfo?
    public var axisZ: HIDElementInfo?
    public var axisRx: HIDElementInfo?
    public var axisRy: HIDElementInfo?
    public var axisRz: HIDElementInfo?
    public var axisSlider: HIDElementInfo?
    public var axisDial: HIDElementInfo?
    public var axisWheel: HIDElementInfo?
    public var simSteeringElement: HIDElementInfo?
    public var simAcceleratorElement: HIDElementInfo?
    public var simBrakeElement: HIDElementInfo?
    public var simClutchElement: HIDElementInfo?
    /// Non-steering input axis elements (`reportSize >= 8`) in report descriptor order.
    public var pedalAxisElements: [HIDElementInfo] = []

    public init() {}
}

/// Parses USB HID Report Descriptors (raw bytes) and analyses `[HIDElementInfo]` trees.
public enum HIDReportDescriptorParser {
    private struct GlobalState {
        var usagePage: UInt32 = 0
        var logicalMin: Int = 0
        var logicalMax: Int = 0
        var logicalMaxUnsigned: UInt32 = 0
        var physicalMin: Int = 0
        var physicalMax: Int = 0
        var physicalMaxUnsigned: UInt32 = 0
        var unitExponent: Int = 0
        var reportSize: UInt32 = 0
        var reportID: UInt32 = 0
        var reportCount: UInt32 = 0
    }

    private struct LocalState {
        var usages: [UInt32] = []
        var usageMin: UInt32?
        var usageMax: UInt32?
    }

    private struct OffsetKey: Hashable {
        var kind: HIDElementInfo.Kind
        var reportID: UInt32
    }

    /// Parses a raw USB HID report descriptor byte array into `[HIDElementInfo]` with bit offsets.
    public static func parse(bytes: [UInt8]) -> [HIDElementInfo] {
        var elements: [HIDElementInfo] = []
        var global = GlobalState()
        var globalStack: [GlobalState] = []
        var local = LocalState()
        var collectionStack: [UInt32] = []
        var bitOffsets: [OffsetKey: Int] = [:]
        var nextCookie: UInt32 = 1

        var i = 0
        while i < bytes.count {
            let prefix = bytes[i]
            i += 1
            if prefix == 0xFE {
                // Long item
                guard i + 2 <= bytes.count else { break }
                let dataSize = Int(bytes[i])
                i += 2 + dataSize
                continue
            }

            let sizeCode = Int(prefix & 0x03)
            let dataSize = sizeCode == 3 ? 4 : sizeCode
            let itemType = (prefix >> 2) & 0x03
            let itemTag = (prefix >> 4) & 0x0F
            guard i + dataSize <= bytes.count else { break }

            let unsignedVal: UInt32
            let signedVal: Int
            switch dataSize {
            case 0:
                unsignedVal = 0
                signedVal = 0
            case 1:
                let b = bytes[i]
                unsignedVal = UInt32(b)
                signedVal = Int(Int8(bitPattern: b))
            case 2:
                let u = UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8)
                unsignedVal = UInt32(u)
                signedVal = Int(Int16(bitPattern: u))
            default:
                let u = UInt32(bytes[i])
                    | (UInt32(bytes[i + 1]) << 8)
                    | (UInt32(bytes[i + 2]) << 16)
                    | (UInt32(bytes[i + 3]) << 24)
                unsignedVal = u
                signedVal = Int(Int32(bitPattern: u))
            }
            i += dataSize

            switch itemType {
            case 0: // Main
                switch itemTag {
                case 0x08, 0x09, 0x0B: // Input (0x08), Output (0x09), Feature (0x0B)
                    let kind: HIDElementInfo.Kind = itemTag == 0x08 ? .input : (itemTag == 0x09 ? .output : .feature)
                    let isConstant = (unsignedVal & 0x01) != 0
                    let key = OffsetKey(kind: kind, reportID: global.reportID)
                    var currentBitOffset = bitOffsets[key, default: 0]
                    let count = Int(global.reportCount)
                    let size = Int(global.reportSize)

                    var resolvedUsages = local.usages
                    if resolvedUsages.isEmpty, let uMin = local.usageMin, let uMax = local.usageMax, uMax >= uMin {
                        resolvedUsages = Array(uMin...uMax)
                    }

                    // If Logical Minimum is non-negative (e.g. 0) and Logical Maximum was encoded as 0xFF or 0xFFFF
                    // (which sign-extends to -1 in 8/16-bit), interpret Logical/Physical Max as unsigned.
                    let resolvedLogicalMax: Int
                    if global.logicalMin >= 0 && global.logicalMax < global.logicalMin {
                        resolvedLogicalMax = Int(global.logicalMaxUnsigned)
                    } else {
                        resolvedLogicalMax = global.logicalMax
                    }
                    let resolvedPhysicalMax: Int
                    if global.physicalMin >= 0 && global.physicalMax < global.physicalMin {
                        resolvedPhysicalMax = Int(global.physicalMaxUnsigned)
                    } else {
                        resolvedPhysicalMax = global.physicalMax
                    }

                    if !isConstant && count > 0 && size > 0 {
                        let parent = collectionStack.last ?? 0
                        for idx in 0..<count {
                            let u: UInt32
                            if !resolvedUsages.isEmpty {
                                u = resolvedUsages[min(idx, resolvedUsages.count - 1)]
                            } else {
                                u = 0
                            }
                            let elem = HIDElementInfo(
                                cookie: nextCookie,
                                kind: kind,
                                usagePage: global.usagePage,
                                usage: u,
                                reportID: global.reportID,
                                reportSize: global.reportSize,
                                reportCount: 1,
                                logicalMin: global.logicalMin,
                                logicalMax: resolvedLogicalMax,
                                physicalMin: global.physicalMin,
                                physicalMax: resolvedPhysicalMax,
                                unitExponent: global.unitExponent,
                                parentCookie: parent,
                                bitOffset: currentBitOffset
                            )
                            nextCookie &+= 1
                            elements.append(elem)
                            currentBitOffset += size
                        }
                    } else {
                        currentBitOffset += count * size
                    }
                    bitOffsets[key] = currentBitOffset
                    local = LocalState()

                case 0x0A: // Collection
                    let u = local.usages.first ?? local.usageMin ?? 0
                    let parent = collectionStack.last ?? 0
                    let cookie = nextCookie
                    nextCookie &+= 1
                    let col = HIDElementInfo(
                        cookie: cookie,
                        kind: .collection,
                        usagePage: global.usagePage,
                        usage: u,
                        reportID: global.reportID,
                        reportSize: 0,
                        reportCount: 0,
                        logicalMin: 0,
                        logicalMax: 0,
                        parentCookie: parent
                    )
                    elements.append(col)
                    collectionStack.append(cookie)
                    local = LocalState()

                case 0x0C: // End Collection
                    _ = collectionStack.popLast()
                    local = LocalState()

                default:
                    local = LocalState()
                }

            case 1: // Global
                switch itemTag {
                case 0x00: global.usagePage = unsignedVal
                case 0x01: global.logicalMin = signedVal
                case 0x02:
                    global.logicalMax = signedVal
                    global.logicalMaxUnsigned = unsignedVal
                case 0x03: global.physicalMin = signedVal
                case 0x04:
                    global.physicalMax = signedVal
                    global.physicalMaxUnsigned = unsignedVal
                case 0x05: global.unitExponent = signedVal
                case 0x07: global.reportSize = unsignedVal
                case 0x08: global.reportID = unsignedVal
                case 0x09: global.reportCount = unsignedVal
                case 0x0A: globalStack.append(global)
                case 0x0B: if let popped = globalStack.popLast() { global = popped }
                default: break
                }

            case 2: // Local
                switch itemTag {
                case 0x00:
                    local.usages.append(unsignedVal)
                case 0x01:
                    local.usageMin = unsignedVal
                    if let uMax = local.usageMax, uMax >= unsignedVal {
                        local.usages.append(contentsOf: unsignedVal...uMax)
                        local.usageMin = nil
                        local.usageMax = nil
                    }
                case 0x02:
                    local.usageMax = unsignedVal
                    if let uMin = local.usageMin, unsignedVal >= uMin {
                        local.usages.append(contentsOf: uMin...unsignedVal)
                        local.usageMin = nil
                        local.usageMax = nil
                    }
                default: break
                }

            default:
                break
            }
        }

        return elements
    }

    /// Analyses `[HIDElementInfo]` to locate PID force-feedback report IDs and input controls.
    ///
    /// Logical pedal axis mapping (matching Logitech G29/G920 and standard USB HID wheel descriptors):
    /// - **Steering**: `simSteering` (`0x02:0xC8`), `gdWheel` (`0x01:0x38`), or primary `gdX` (`0x01:0x30`).
    /// - **Throttle (Gas)**: `simAccelerator` (`0x02:0xBB`) or `Axis.Y` (`gdY` `0x01:0x31`).
    /// - **Brake**: `simBrake` (`0x02:0xC4`) or `Axis.Rz` (`gdRz` `0x01:0x35`).
    /// - **Clutch**: `simClutch` (`0x02:0xC6`), secondary `Axis.X` (`gdX` `0x01:0x30`), `Axis.Slider` (`gdSlider` `0x01:0x36`), or `Axis.Z` (`gdZ` `0x01:0x32`).
    public static func analyze(elements: [HIDElementInfo]) -> HIDPIDDescriptorLayout {
        var layout = HIDPIDDescriptorLayout()
        var byCookie: [UInt32: HIDElementInfo] = [:]
        for e in elements { byCookie[e.cookie] = e }

        // Helper: find nearest collection usage on page 0x0F for an element.
        func pidCollectionUsage(for element: HIDElementInfo) -> UInt32? {
            var cur = element.parentCookie
            var hops = 0
            while cur != 0, hops < 16, let parent = byCookie[cur] {
                if parent.usagePage == HIDUsage.pagePID && parent.kind == .collection {
                    return parent.usage
                }
                cur = parent.parentCookie
                hops += 1
            }
            return nil
        }

        for e in elements {
            // Check PID collections and child elements
            if e.usagePage == HIDUsage.pagePID {
                let colUsage = e.kind == .collection ? e.usage : (pidCollectionUsage(for: e) ?? e.usage)
                let repID = UInt8(clamping: e.reportID == 0 ? 1 : e.reportID)

                switch colUsage {
                case HIDUsage.pidSetEffectReport:
                    layout.setEffectReportID = repID
                    layout.hasPIDForceFeedback = true
                case HIDUsage.pidSetEnvelopeReport:
                    layout.setEnvelopeReportID = repID
                case HIDUsage.pidSetConditionReport:
                    layout.setConditionReportID = repID
                case HIDUsage.pidSetPeriodicReport:
                    layout.setPeriodicReportID = repID
                case HIDUsage.pidSetConstantForceReport:
                    layout.setConstantForceReportID = repID
                    layout.hasPIDForceFeedback = true
                    if e.usage == HIDUsage.pidMagnitude && e.logicalMax > e.logicalMin {
                        layout.constantForceLogicalMin = e.logicalMin
                        layout.constantForceLogicalMax = e.logicalMax
                    }
                case HIDUsage.pidEffectOperationReport:
                    layout.effectOperationReportID = repID
                    layout.hasPIDForceFeedback = true
                case HIDUsage.pidBlockFreeReport:
                    layout.blockFreeReportID = repID
                case HIDUsage.pidDeviceControlReport:
                    layout.deviceControlReportID = repID
                    layout.hasPIDForceFeedback = true
                case HIDUsage.pidDeviceGainReport:
                    layout.deviceGainReportID = repID
                case HIDUsage.pidCreateNewEffectReport:
                    layout.createNewEffectReportID = repID
                case HIDUsage.pidBlockLoadReport:
                    layout.blockLoadReportID = repID
                default:
                    // Also handle flat descriptors where the report usage is directly on the output/feature item
                    if e.kind == .output && e.usage == HIDUsage.pidMagnitude {
                        layout.setConstantForceReportID = repID
                        layout.hasPIDForceFeedback = true
                        if e.logicalMax > e.logicalMin {
                            layout.constantForceLogicalMin = e.logicalMin
                            layout.constantForceLogicalMax = e.logicalMax
                        }
                    } else if e.kind == .output && e.usage == HIDUsage.pidDeviceControl {
                        layout.deviceControlReportID = repID
                        layout.hasPIDForceFeedback = true
                    } else if e.kind == .output && e.usage == HIDUsage.pidDeviceGain {
                        layout.deviceGainReportID = repID
                    } else if e.kind == .output && e.usage == HIDUsage.pidEffectOperation {
                        layout.effectOperationReportID = repID
                        layout.hasPIDForceFeedback = true
                    }
                }
            }

            // Input controls
            if e.kind == .input {
                if e.usagePage == HIDUsage.pageSimulation && e.reportSize >= 8 {
                    switch e.usage {
                    case HIDUsage.simSteering where layout.simSteeringElement == nil:
                        layout.simSteeringElement = e
                    case HIDUsage.simAccelerator where layout.simAcceleratorElement == nil:
                        layout.simAcceleratorElement = e
                        layout.pedalAxisElements.append(e)
                    case HIDUsage.simBrake where layout.simBrakeElement == nil:
                        layout.simBrakeElement = e
                        layout.pedalAxisElements.append(e)
                    case HIDUsage.simClutch where layout.simClutchElement == nil:
                        layout.simClutchElement = e
                        layout.pedalAxisElements.append(e)
                    default: break
                    }
                } else if e.usagePage == HIDUsage.pageGenericDesktop && e.reportSize >= 8 {
                    switch e.usage {
                    case HIDUsage.gdWheel:
                        if layout.axisWheel == nil {
                            layout.axisWheel = e
                        }
                    case HIDUsage.gdX:
                        if layout.axisX == nil && layout.axisWheel == nil && layout.simSteeringElement == nil {
                            layout.axisX = e
                        } else if layout.axisSecondaryX == nil {
                            layout.axisSecondaryX = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdY:
                        if layout.axisY == nil {
                            layout.axisY = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdZ:
                        if layout.axisZ == nil {
                            layout.axisZ = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdRx:
                        if layout.axisRx == nil {
                            layout.axisRx = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdRy:
                        if layout.axisRy == nil {
                            layout.axisRy = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdRz:
                        if layout.axisRz == nil {
                            layout.axisRz = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdSlider:
                        if layout.axisSlider == nil {
                            layout.axisSlider = e
                            layout.pedalAxisElements.append(e)
                        }
                    case HIDUsage.gdDial:
                        if layout.axisDial == nil {
                            layout.axisDial = e
                        }
                    default: break
                    }
                } else if e.usagePage == HIDUsage.pageButton && e.reportSize == 1 {
                    layout.buttonElements.append(e)
                }
            }
        }

        // Resolve canonical default elements:
        // 1. Steering: Sim.Steering -> GD.Wheel -> primary GD.X
        layout.steeringElement = layout.simSteeringElement ?? layout.axisWheel ?? layout.axisX

        // 2. Brake: Sim.Brake -> GD.Rz (Axis.Rz).
        //    Only fall back to GD.Z when the device has no Sim.Brake and no GD.Rz at all (e.g. a 2-pedal generic controller).
        layout.brakeElement = layout.simBrakeElement ?? layout.axisRz ?? layout.axisZ
        let unusedAxisZ = (layout.brakeElement?.cookie != layout.axisZ?.cookie) ? layout.axisZ : nil

        // 3. Throttle (Gas):
        //    - Sim.Accelerator (0x02:0xBB) if present.
        //    - On real Logitech G29 / G27 / G25 descriptors (`09 30` X Steering, `09 32` Z Byte 6, `09 35` Rz Byte 7, `09 31` Y Byte 8),
        //      Byte 6 (1st pedal byte, physical Gas/Throttle) is tagged with `Usage (Z)` (0x32) while Byte 8 (3rd pedal byte, physical Clutch)
        //      is tagged with `Usage (Y)` (0x31). When `unusedAxisZ` is present alongside `axisRz`, `unusedAxisZ` is Throttle.
        //    - Otherwise fall back to `GD.Y` (0x31).
        layout.throttleElement = layout.simAcceleratorElement ?? unusedAxisZ ?? layout.axisY

        // 4. Clutch:
        //    - Sim.Clutch -> secondary GD.X -> GD.Slider -> unused GD.Y (Byte 8 on Logitech G29 when GD.Z is Throttle) -> unused GD.Z -> GD.Rx -> GD.Ry
        let unusedAxisY = (layout.throttleElement?.cookie != layout.axisY?.cookie) ? layout.axisY : nil
        let remainingAxisZ = (layout.throttleElement?.cookie != unusedAxisZ?.cookie) ? unusedAxisZ : nil
        layout.clutchElement = layout.simClutchElement
            ?? layout.axisSecondaryX
            ?? layout.axisSlider
            ?? unusedAxisY
            ?? remainingAxisZ
            ?? layout.axisRx
            ?? layout.axisRy

        return layout
    }

    /// Resolves which `HIDElementInfo` should drive a given pedal role under `PedalSettings`.
    public static func resolvePedalElement(
        role: PedalRole,
        source: PedalAxisSource,
        layout: HIDPIDDescriptorLayout
    ) -> HIDElementInfo? {
        switch source {
        case .auto:
            switch role {
            case .throttle:
                return layout.throttleElement ?? layout.simAcceleratorElement ?? layout.axisZ ?? layout.axisY
            case .brake:
                return layout.brakeElement ?? layout.simBrakeElement ?? layout.axisRz
            case .clutch:
                return layout.clutchElement ?? layout.simClutchElement ?? layout.axisSecondaryX ?? layout.axisSlider ?? layout.axisY
            }
        case .axisY:
            return layout.axisY ?? layout.simAcceleratorElement
        case .axisRz:
            return layout.axisRz ?? layout.simBrakeElement
        case .axisX:
            return layout.axisSecondaryX ?? layout.axisSlider ?? layout.clutchElement
        case .axisSlider:
            return layout.axisSlider ?? layout.axisSecondaryX ?? layout.clutchElement
        case .axisZ:
            return layout.axisZ ?? layout.throttleElement ?? layout.clutchElement
        case .axisRx:
            return layout.axisRx
        case .axisRy:
            return layout.axisRy
        case .simAccelerator:
            return layout.simAcceleratorElement ?? layout.throttleElement
        case .simBrake:
            return layout.simBrakeElement ?? layout.axisRz
        case .simClutch:
            return layout.simClutchElement ?? layout.clutchElement
        case .pedalIndex0:
            return layout.pedalAxisElements.indices.contains(0) ? layout.pedalAxisElements[0] : layout.throttleElement
        case .pedalIndex1:
            return layout.pedalAxisElements.indices.contains(1) ? layout.pedalAxisElements[1] : layout.brakeElement
        case .pedalIndex2:
            return layout.pedalAxisElements.indices.contains(2) ? layout.pedalAxisElements[2] : layout.clutchElement
        }
    }

    public enum PedalRole: Sendable, Equatable {
        case throttle, brake, clutch
    }

    /// Extracts and calibrates `(throttle, brake, clutch)` in `0.0...1.0` from a descriptor layout and report payload.
    ///
    /// - Parameters:
    ///   - isLogitechDevice: True for Logitech wheels (G29, G920, G27, G25, DFGT, G923) whose pedal ADC values are active-low (`255` = unpressed `0%`, `0` = fully pressed `100%`).
    public static func extractPedals(
        layout: HIDPIDDescriptorLayout,
        payload: UnsafeRawBufferPointer,
        settings: PedalSettings = PedalSettings(),
        isLogitechDevice: Bool
    ) -> (throttle: Double, brake: Double, clutch: Double) {
        let activeLow: Bool
        switch settings.profile {
        case .logitechG29G920:
            activeLow = true
        case .standardHID:
            activeLow = false
        case .auto, .custom:
            activeLow = isLogitechDevice
        }

        let thSource: PedalAxisSource
        let brSource: PedalAxisSource
        let clSource: PedalAxisSource
        switch settings.profile {
        case .logitechG29G920:
            thSource = settings.throttleSource
            brSource = settings.brakeSource == .auto ? .axisRz : settings.brakeSource
            clSource = settings.clutchSource
        case .auto, .standardHID, .custom:
            thSource = settings.throttleSource
            brSource = settings.brakeSource
            clSource = settings.clutchSource
        }

        var throttle = 0.0
        var brake = 0.0
        var clutch = 0.0

        if let thElem = resolvePedalElement(role: .throttle, source: thSource, layout: layout),
           let rawTh = extractValue(for: thElem, payload: payload) {
            let unit = normalize(rawTh, element: thElem, signed: false)
            throttle = calibratePedalValue(
                unit,
                activeLow: activeLow,
                invert: settings.invertThrottle,
                minDeadzone: settings.minDeadzone,
                maxDeadzone: settings.maxDeadzone
            )
        }

        if let brElem = resolvePedalElement(role: .brake, source: brSource, layout: layout),
           let rawBr = extractValue(for: brElem, payload: payload) {
            let unit = normalize(rawBr, element: brElem, signed: false)
            brake = calibratePedalValue(
                unit,
                activeLow: activeLow,
                invert: settings.invertBrake,
                minDeadzone: settings.minDeadzone,
                maxDeadzone: settings.maxDeadzone
            )
        }

        if let clElem = resolvePedalElement(role: .clutch, source: clSource, layout: layout),
           let rawCl = extractValue(for: clElem, payload: payload) {
            let unit = normalize(rawCl, element: clElem, signed: false)
            clutch = calibratePedalValue(
                unit,
                activeLow: activeLow,
                invert: settings.invertClutch,
                minDeadzone: settings.minDeadzone,
                maxDeadzone: settings.maxDeadzone
            )
        }

        return (throttle, brake, clutch)
    }

    /// Maps raw 8-bit pedal bytes (`axisY`, `axisRz`, `axisClutch`) through `PedalSettings` when decoding raw reports without descriptor elements.
    public static func resolveRawPedalBytes(
        axisY: UInt8,
        axisRz: UInt8,
        axisClutch: UInt8?,
        settings: PedalSettings = PedalSettings(),
        isLogitechDevice: Bool = true
    ) -> (throttle: Double, brake: Double, clutch: Double) {
        let activeLow: Bool
        switch settings.profile {
        case .logitechG29G920:
            activeLow = true
        case .standardHID:
            activeLow = false
        case .auto, .custom:
            activeLow = isLogitechDevice
        }

        func pickByte(for role: PedalRole, source: PedalAxisSource) -> UInt8? {
            switch source {
            case .auto:
                switch role {
                case .throttle: return axisY
                case .brake: return axisRz
                case .clutch: return axisClutch
                }
            case .axisZ:
                return role == .throttle ? axisY : axisClutch
            case .axisY:
                return role == .clutch ? axisClutch : axisY
            case .simAccelerator, .pedalIndex0:
                return axisY
            case .axisRz, .simBrake, .pedalIndex1:
                return axisRz
            case .axisX, .axisSlider, .simClutch, .pedalIndex2:
                return axisClutch
            case .axisRx, .axisRy:
                return axisClutch
            }
        }

        let thByte = pickByte(for: .throttle, source: settings.throttleSource)
        let brByte = pickByte(for: .brake, source: settings.brakeSource)
        let clByte = pickByte(for: .clutch, source: settings.clutchSource)

        let throttle = thByte.map {
            calibratePedalValue(
                Double($0) / 255.0,
                activeLow: activeLow,
                invert: settings.invertThrottle,
                minDeadzone: settings.minDeadzone,
                maxDeadzone: settings.maxDeadzone
            )
        } ?? 0.0

        let brake = brByte.map {
            calibratePedalValue(
                Double($0) / 255.0,
                activeLow: activeLow,
                invert: settings.invertBrake,
                minDeadzone: settings.minDeadzone,
                maxDeadzone: settings.maxDeadzone
            )
        } ?? 0.0

        let clutch = clByte.map {
            calibratePedalValue(
                Double($0) / 255.0,
                activeLow: activeLow,
                invert: settings.invertClutch,
                minDeadzone: settings.minDeadzone,
                maxDeadzone: settings.maxDeadzone
            )
        } ?? 0.0

        return (throttle, brake, clutch)
    }

    /// Applies hardware polarity (`activeLow`), user `invert`, and `minDeadzone`/`maxDeadzone` calibration.
    /// Ensures unpressed pedals report `0.0` (0%) and fully pressed pedals report `1.0` (100%).
    @inline(__always)
    public static func calibratePedalValue(
        _ unitValue: Double,
        activeLow: Bool,
        invert: Bool,
        minDeadzone: Double = 0,
        maxDeadzone: Double = 0
    ) -> Double {
        let clampedUnit = clamp(unitValue, 0, 1)
        let polarized = activeLow ? (1.0 - clampedUnit) : clampedUnit
        let directed = invert ? (1.0 - polarized) : polarized
        let lo = clamp(minDeadzone, 0, 0.45)
        let hi = 1.0 - clamp(maxDeadzone, 0, 0.45)
        guard hi > lo else { return clamp(directed, 0, 1) }
        return clamp((directed - lo) / (hi - lo), 0, 1)
    }

    /// Reads an element's raw integer value from a report payload (after stripping any leading report ID byte).
    public static func extractValue(for element: HIDElementInfo, payload: UnsafeRawBufferPointer) -> Int? {
        guard let bitOffset = element.bitOffset else { return nil }
        let bitCount = Int(element.reportSize)
        guard bitCount > 0 && bitCount <= 32 else { return nil }
        let endBit = bitOffset + bitCount
        guard endBit <= payload.count * 8 else { return nil }

        var raw: UInt64 = 0
        let firstByte = bitOffset / 8
        let lastByte = (endBit - 1) / 8
        for b in firstByte...lastByte {
            raw |= UInt64(payload[b]) << ((b - firstByte) * 8)
        }
        let shift = bitOffset % 8
        let mask: UInt64 = bitCount == 64 ? .max : ((1 << bitCount) - 1)
        let unsigned = (raw >> shift) & mask

        if element.logicalMin < 0 {
            let signBit: UInt64 = 1 << (bitCount - 1)
            if (unsigned & signBit) != 0 {
                let signExtended = unsigned | (~mask)
                return Int(Int64(bitPattern: signExtended))
            }
        }
        return Int(unsigned)
    }

    /// Normalises an extracted raw integer into `range` (`-1...1` for steering, `0...1` for pedals).
    public static func normalize(_ raw: Int, element: HIDElementInfo, signed: Bool) -> Double {
        let lo = Double(element.logicalMin)
        var hi = Double(element.logicalMax)
        if hi <= lo && element.logicalMin >= 0 && element.reportSize > 0 && element.reportSize <= 31 {
            hi = Double((1 << Int(element.reportSize)) - 1)
        }
        guard hi > lo else { return 0 }
        let unit = clamp((Double(raw) - lo) / (hi - lo), 0, 1)
        return signed ? (unit * 2 - 1) : unit
    }
}
