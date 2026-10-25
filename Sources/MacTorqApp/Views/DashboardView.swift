import MacTorqCore
import SwiftUI

public struct DashboardView: View {
    @ObservedObject public var vm: AppViewModel

    public init(vm: AppViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topControlBar
                ClippingMeterView(snapshot: vm.snapshot, onReset: vm.resetClipping)

                HStack(alignment: .top, spacing: 16) {
                    wheelAndPedalsCard
                        .frame(maxWidth: .infinity)
                    telemetryCard
                        .frame(maxWidth: .infinity)
                }

                hapticsBreakdownCard
            }
            .padding(16)
        }
    }

    private var topControlBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.snapshot.activeWheelModel.displayName)
                    .font(.title3.bold())
                Text("Preset: \(vm.snapshot.activePreset.name) • Mode: \(vm.snapshot.activePreset.mode.title) • \(Int(vm.snapshot.updateRateHz)) Hz")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            Picker("Sim", selection: Binding(
                get: { vm.selectedGame },
                set: { vm.selectTelemetryGame($0) }
            )) {
                ForEach(TelemetryGame.allCases) { game in
                    Text(game.displayName).tag(game)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 280)

            statusPill(
                title: "\(vm.selectedGame.displayName) (\(vm.selectedGame.transportSummary))",
                active: vm.snapshot.telemetryFresh,
                activeText: "LIVE",
                idleText: "WAITING"
            )
            statusPill(
                title: "Bridge (:\(vm.engine.configuration.bridgePort))",
                active: vm.snapshot.bridgeStatus.connected,
                activeText: "CONNECTED",
                idleText: "IDLE"
            )

            Button(vm.snapshot.demoModeActive ? "Stop Demo Lap" : "Start Demo Lap") {
                vm.toggleDemoMode()
            }
            .buttonStyle(.borderedProminent)
            .tint(vm.snapshot.demoModeActive ? .orange : .blue)

            Button("Zero Torque") {
                vm.emergencyStop()
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var wheelAndPedalsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Wheel & Pedals", systemImage: "steeringwheel")
                    .font(.headline)
                Spacer()
                Menu("Select Device") {
                    Button("Simulated Physics Wheel") {
                        vm.selectSimulatedWheel()
                    }
                    Divider()
                    ForEach(vm.snapshot.discoveredWheels) { w in
                        Button("\(w.model.displayName) [\(w.info.vidPid)]") {
                            vm.selectDiscoveredWheel(w)
                        }
                    }
                    Divider()
                    Button("Rescan USB HID Devices") {
                        vm.rescanDevices()
                    }
                }
                .controlSize(.small)
            }

            HStack(spacing: 24) {
                // Steering wheel dial
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 10)
                        .frame(width: 110, height: 110)
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(Color.cyan, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .frame(width: 110, height: 110)
                        .rotationEffect(.degrees(135 + vm.snapshot.wheelState.angleDegrees))
                    VStack(spacing: 2) {
                        Text(String(format: "%+.1f°", vm.snapshot.wheelState.angleDegrees))
                            .font(.system(.headline, design: .monospaced))
                        Text(String(format: "%.0f° lock", vm.snapshot.activePreset.steering.rotationDegrees))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    let useHardwarePedals = vm.snapshot.wheelState.hasInput && !vm.snapshot.demoModeActive
                    let throttleVal = useHardwarePedals
                        ? vm.snapshot.wheelState.throttle
                        : max(vm.snapshot.wheelState.throttle, Double(vm.snapshot.telemetry.carTelemetry.throttle))
                    let brakeVal = useHardwarePedals
                        ? vm.snapshot.wheelState.brake
                        : max(vm.snapshot.wheelState.brake, Double(vm.snapshot.telemetry.carTelemetry.brake))
                    pedalBar("Throttle", value: throttleVal, color: .green)
                    pedalBar("Brake", value: brakeVal, color: .red)
                    pedalBar("Clutch", value: vm.snapshot.wheelState.clutch, color: .yellow)
                    Text("Velocity: \(String(format: "%+.0f", vm.snapshot.wheelState.velocityDegPerSec)) °/s • Pedals: \(vm.snapshot.activePreset.pedals.profile.title)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var telemetryCard: some View {
        let ct = vm.snapshot.telemetry.carTelemetry
        let m = vm.snapshot.telemetry.motion
        let mx = vm.snapshot.telemetry.motionEx

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("\(vm.selectedGame.displayName) Live Telemetry", systemImage: "speedometer")
                    .font(.headline)
                Spacer()
                // 5-LED Rev Bar
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { i in
                        let threshold = Double(i + 1) / 5.0
                        let lit = vm.snapshot.haptics.ledFraction >= threshold - 0.1
                        Circle()
                            .fill(lit ? (i < 2 ? Color.green : (i < 4 ? Color.red : Color.purple)) : Color.secondary.opacity(0.25))
                            .frame(width: 10, height: 10)
                    }
                }
            }

            HStack(spacing: 20) {
                VStack(alignment: .leading) {
                    Text("\(ct.speedKph)")
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                    Text("KM/H")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text(gearText(ct.gear))
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .foregroundStyle(.cyan)
                    Text("GEAR")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("\(ct.engineRPM)")
                        .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    Text("RPM \(ct.drs != 0 ? "• DRS" : "")")
                        .font(.caption2)
                        .foregroundStyle(ct.drs != 0 ? .green : .secondary)
                }
            }

            Divider()

            HStack(spacing: 16) {
                Text(String(format: "Lat G: %+.2fG", m.gForceLateral))
                Text(String(format: "Long G: %+.2fG", m.gForceLongitudinal))
                Text(String(format: "Front Axle: %+.0f N", mx.wheelLatForce[F1Wheel.frontLeft] + mx.wheelLatForce[F1Wheel.frontRight]))
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var hapticsBreakdownCard: some View {
        let h = vm.snapshot.haptics
        let items: [(String, Double)] = [
            ("DirectInput Bridge", vm.snapshot.nativeForce),
            ("Telemetry SAT", h.aligningTorque),
            ("Conditioning", h.conditioning),
            ("1. Kerbs", h.curbs),
            ("2. Road Texture", h.roadTexture),
            ("3. Off-Track", h.offTrack),
            ("4. ABS Pulse", h.absVibration),
            ("5. Traction Slip", h.tractionSlip),
            ("6. Wheel Lock", h.wheelLock),
            ("7. Gear Shift", h.gearShift),
            ("8. Impacts", h.impacts),
            ("9. Engine RPM", h.engine),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            Label("Real-Time Force & 9-Layer Haptics Breakdown", systemImage: "slider.horizontal.below.waveform")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(items, id: \.0) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.0)
                                .font(.caption)
                            Spacer()
                            Text(String(format: "%+.2f", item.1))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: min(1.0, abs(item.1)))
                            .tint(abs(item.1) > 0.01 ? .cyan : .secondary)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func pedalBar(_ label: String, value: Double, color: Color) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .frame(width: 55, alignment: .leading)
            ProgressView(value: clamp(value, 0, 1))
                .tint(color)
            Text(String(format: "%3.0f%%", clamp(value, 0, 1) * 100))
                .font(.system(.caption2, design: .monospaced))
                .frame(width: 36, alignment: .trailing)
        }
    }

    private func statusPill(title: String, active: Bool, activeText: String, idleText: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(active ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
            Text("\(title): \(active ? activeText : idleText)")
                .font(.caption.bold())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
    }

    private func gearText(_ gear: Int8) -> String {
        switch gear {
        case -1: "R"
        case 0: "N"
        default: "\(gear)"
        }
    }
}
