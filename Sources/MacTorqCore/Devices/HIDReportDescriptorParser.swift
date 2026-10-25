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

    public init() {}
}

/// Parses USB HID Report Descriptors (raw bytes) and analyses `[HIDElementInfo]` trees.
public enum HIDReportDescriptorParser {
    private struct GlobalState {
        var usagePage: UInt32 = 0
        var logicalMin: Int = 0
        var logicalMax: Int = 0
        var physicalMin: Int = 0
        var physicalMax: Int = 0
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
                                logicalMax: global.logicalMax,
                                physicalMin: global.physicalMin,
                                physicalMax: global.physicalMax,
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
                case 0x02: global.logicalMax = signedVal
                case 0x03: global.physicalMin = signedVal
                case 0x04: global.physicalMax = signedVal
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
                case 0x00: local.usages.append(unsignedVal)
                case 0x01: local.usageMin = unsignedVal
                case 0x02: local.usageMax = unsignedVal
                default: break
                }

            default:
                break
            }
        }

        return elements
    }

    /// Analyses `[HIDElementInfo]` to locate PID force-feedback report IDs and input controls.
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
                if e.usagePage == HIDUsage.pageSimulation {
                    switch e.usage {
                    case HIDUsage.simSteering where layout.steeringElement == nil:
                        layout.steeringElement = e
                    case HIDUsage.simAccelerator where layout.throttleElement == nil:
                        layout.throttleElement = e
                    case HIDUsage.simBrake where layout.brakeElement == nil:
                        layout.brakeElement = e
                    case HIDUsage.simClutch where layout.clutchElement == nil:
                        layout.clutchElement = e
                    default: break
                    }
                } else if e.usagePage == HIDUsage.pageGenericDesktop {
                    switch e.usage {
                    case HIDUsage.gdX, HIDUsage.gdWheel:
                        if layout.steeringElement == nil && e.reportSize >= 8 {
                            layout.steeringElement = e
                        }
                    case HIDUsage.gdY:
                        if layout.throttleElement == nil && e.reportSize >= 8 {
                            layout.throttleElement = e
                        }
                    case HIDUsage.gdZ:
                        if layout.brakeElement == nil && e.reportSize >= 8 {
                            layout.brakeElement = e
                        }
                    case HIDUsage.gdRz, HIDUsage.gdSlider:
                        if layout.clutchElement == nil && e.reportSize >= 8 {
                            layout.clutchElement = e
                        }
                    default: break
                    }
                } else if e.usagePage == HIDUsage.pageButton && e.reportSize == 1 {
                    layout.buttonElements.append(e)
                }
            }
        }

        return layout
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
        let hi = Double(element.logicalMax)
        guard hi > lo else { return 0 }
        let unit = clamp((Double(raw) - lo) / (hi - lo), 0, 1)
        return signed ? (unit * 2 - 1) : unit
    }
}
