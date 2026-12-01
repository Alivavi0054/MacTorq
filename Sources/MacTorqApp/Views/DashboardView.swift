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
                header
                statusTiles

                HStack(alignment: .top, spacing: 16) {
                    wheelAndPedalsCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    telemetryCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)

                ClippingMeterView(snapshot: vm.snapshot, onReset: vm.resetClipping)

                // Per-layer detail is for tuning, not driving, so it starts folded away.
                DisclosureGroup {
                    hapticsGrid
                        .padding(.top, 10)
                } label: {
                    Label("Haptic layers (advanced)", systemImage: "slider.horizontal.below.waveform")
                        .font(.headline)
                }
                .card(accent: Theme.accent)
            }
            .padding(20)
        }
    }

    // MARK: - Header & status

    private var header: some View {
        PageHeader(
            title: "Dashboard",
            subtitle: "\(vm.snapshot.activeWheelModel.displayName) · \(vm.snapshot.activePreset.name)",
            symbol: "gauge.with.dots.needle.67percent"
        ) {
            Button {
                vm.toggleDemoMode()
            } label: {
                Label(vm.snapshot.demoModeActive ? "Stop Demo" : "Demo Lap",
                      systemImage: vm.snapshot.demoModeActive ? "stop.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(vm.snapshot.demoModeActive ? .orange : Theme.accent)
            .help("Drive a simulated lap to feel the force feedback without a game (⌘D)")

            Button(role: .destructive) {
                vm.emergencyStop()
            } label: {
                Label("Zero Torque", systemImage: "hand.raised.fill")
            }
            .buttonStyle(.bordered)
            .tint(Theme.danger)
            .help("Immediately release all force on the wheel (⌘.)")
        }
        .controlSize(.large)
    }

    /// Three equal tiles answering "is everything connected?" at a glance.
    private var statusTiles: some View {
        HStack(spacing: 12) {
            statusTile(
                icon: "flag.checkered",
                title: "Game",
                value: vm.selectedGame.displayName,
                active: true,
                tint: Theme.accent
            ) {
                Menu {
                    ForEach(TelemetryGame.allCases) { game in
                        Button(game.displayName) { vm.selectTelemetryGame(game) }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Choose which game's telemetry to listen for")
            }
            statusTile(
                icon: "antenna.radiowaves.left.and.right",
                title: "Telemetry",
                value: vm.snapshot.telemetryFresh ? "Live" : "Waiting for game",
                active: vm.snapshot.telemetryFresh,
                tint: Theme.live
            ) { EmptyView() }
            statusTile(
                icon: "bolt.horizontal.circle",
                title: "Force feedback",
                value: vm.snapshot.bridgeStatus.connected ? "Game connected" : "Idle",
                active: vm.snapshot.bridgeStatus.connected,
                tint: Theme.live
            ) { EmptyView() }
        }
    }

    private func statusTile<Accessory: View>(
        icon: String,
        title: String,
        value: String,
        active: Bool,
        tint: Color,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? tint : Color.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill((active ? tint : Color.secondary).opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            accessory()
        }
        .frame(maxWidth: .infinity)
        .card(accent: active ? tint : Theme.accent)
    }

    private var wheelAndPedalsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Wheel & Pedals", systemImage: "steeringwheel")
                    .font(.headline)
                Spacer()
                Menu {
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
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Choose wheel")
            }

            HStack(spacing: 24) {
                // Steering wheel dial
                ZStack {
                    Circle()
                        .stroke(Theme.well, lineWidth: 10)
                        .frame(width: 110, height: 110)
                    // Rim hue tracks output torque: cyan when light, amber then red
                    // as the wheel approaches its clipping limit.
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(
                            AngularGradient(
                                colors: [Theme.steering, Theme.load(abs(vm.snapshot.outputTorque))],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 10, lineCap: .round)
                        )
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
                    pedalBar("Throttle", value: throttleVal, color: Theme.throttle)
                    pedalBar("Brake", value: brakeVal, color: Theme.brake)
                    pedalBar("Clutch", value: vm.snapshot.wheelState.clutch, color: Theme.clutch)
                }
            }
        }
        .card(accent: Theme.accent)
    }

    private var telemetryCard: some View {
        let ct = vm.snapshot.telemetry.carTelemetry
        let m = vm.snapshot.telemetry.motion

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Live Telemetry", systemImage: "speedometer")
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
                        .foregroundStyle(vm.snapshot.telemetryFresh ? Theme.live : Color.secondary)
                    Text("KM/H")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text(gearText(ct.gear))
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.steering)
                    Text("GEAR")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("\(ct.engineRPM)")
                        .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    Text("RPM \(ct.drs != 0 ? "• DRS" : "")")
                        .font(.caption2)
                        .foregroundStyle(ct.drs != 0 ? Theme.live : Color.secondary)
                }
            }

            Divider()

            HStack(spacing: 16) {
                Text(String(format: "Lateral %+.1f G", m.gForceLateral))
                Text(String(format: "Braking/accel %+.1f G", m.gForceLongitudinal))
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        .card(accent: Theme.accent)
    }

    private var hapticsGrid: some View {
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
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.element.0) { index, item in
                    // Each layer keeps its own hue so an active contribution is
                    // identifiable at a glance; inactive layers stay muted.
                    let layerColor = Theme.hapticLayer(index)
                    let magnitude = min(1.0, abs(item.1))
                    let isActive = magnitude > 0.01
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.0)
                                .font(.caption)
                                .foregroundStyle(isActive ? .primary : .secondary)
                            Spacer()
                            Text(String(format: "%+.2f", item.1))
                                .font(.system(.caption2, design: .monospaced).bold())
                                .foregroundStyle(isActive ? layerColor : Color.secondary)
                        }
                        ProgressView(value: magnitude)
                            .tint(isActive ? layerColor : Color.secondary.opacity(0.4))
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isActive ? layerColor.opacity(0.12) : Theme.well)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isActive ? layerColor.opacity(0.45) : Color.clear, lineWidth: 1)
                    )
                    .animation(.easeOut(duration: 0.15), value: isActive)
                }
            }
        }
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

    private func gearText(_ gear: Int8) -> String {
        switch gear {
        case -1: "R"
        case 0: "N"
        default: "\(gear)"
        }
    }
}
