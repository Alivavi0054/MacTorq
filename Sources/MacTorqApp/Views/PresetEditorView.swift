import MacTorqCore
import SwiftUI

public struct PresetEditorView: View {
    @ObservedObject public var vm: AppViewModel

    public init(vm: AppViewModel) {
        self.vm = vm
    }

    public var body: some View {
        HSplitView {
            presetListSidebar
                .frame(minWidth: 230, maxWidth: 280)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    steeringAndOutputCard
                    pedalsCard
                    advancedHapticCurveCard
                    nativeAndTelemetryCard
                    hapticsCard
                }
                .padding(16)
            }
        }
    }

    private var presetListSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Presets")
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.top, 12)

            List(vm.presets, id: \.id) { p in
                Button {
                    vm.selectPreset(p)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                                .font(.body.weight(p.id == vm.editingPreset.id ? .bold : .regular))
                            Text("\(p.mode.title) • \(Int(p.steering.rotationDegrees))°")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if p.isFactory {
                            Text("Factory")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.2)))
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.vertical, 3)
            }

            HStack {
                Button("Duplicate") {
                    vm.duplicateCurrentPreset()
                }
                .controlSize(.small)
                if !vm.editingPreset.isFactory {
                    Button("Delete", role: .destructive) {
                        vm.deleteCurrentPreset()
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
        }
    }

    private var headerCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(vm.editingPreset.name)
                    .font(.title2.bold())
                Text(vm.editingPreset.notes.isEmpty ? "ID: \(vm.editingPreset.id)" : vm.editingPreset.notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Mode", selection: $vm.editingPreset.mode) {
                ForEach(FFBMode.allCases) { m in
                    Text(m.title).tag(m)
                }
            }
            .frame(width: 240)
            .onChange(of: vm.editingPreset.mode) { _, _ in vm.applyEditingPresetLive() }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var steeringAndOutputCard: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Steering & Conditioning", systemImage: "dial.medium")
                    .font(.headline)
                sliderRow("Rotation Lock", value: $vm.editingPreset.steering.rotationDegrees, range: 180...1080, format: "%.0f°")
                sliderRow("Soft-Lock Strength", value: $vm.editingPreset.steering.softLockStrength, range: 0...1, format: "%.0f%%", scale: 100)
                Toggle("Invert Force Direction", isOn: $vm.editingPreset.steering.invertForce)
                    .onChange(of: vm.editingPreset.steering.invertForce) { _, _ in vm.applyEditingPresetLive() }
                Divider()
                sliderRow("Viscous Damping", value: $vm.editingPreset.conditioning.damping, range: 0...1, format: "%.0f%%", scale: 100)
                sliderRow("Coulomb Friction", value: $vm.editingPreset.conditioning.friction, range: 0...1, format: "%.0f%%", scale: 100)
                sliderRow("Rim Inertia", value: $vm.editingPreset.conditioning.inertia, range: 0...1, format: "%.0f%%", scale: 100)
                sliderRow("Center Spring", value: $vm.editingPreset.conditioning.centerSpring, range: 0...1, format: "%.0f%%", scale: 100)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

            VStack(alignment: .leading, spacing: 10) {
                Label("Torque Limiter & Output Protection", systemImage: "shield.lefthalf.filled")
                    .font(.headline)
                sliderRow("Master Gain", value: $vm.editingPreset.output.masterGain, range: 0...1, format: "%.0f%%", scale: 100)
                sliderRow("Hard Torque Ceiling", value: $vm.editingPreset.output.torqueCeiling, range: 0.1...1, format: "%.0f%%", scale: 100)
                sliderRow("Soft-Knee Compression", value: $vm.editingPreset.output.softKnee, range: 0.5...1, format: "%.0f%%", scale: 100)
                sliderRow("Slew Rate Limit", value: $vm.editingPreset.output.slewRatePerSecond, range: 5...300, format: "%.0f /s")
                sliderRow("Minimum Force (Deadband)", value: $vm.editingPreset.output.minimumForce, range: 0...0.2, format: "%.1f%%", scale: 100)
                sliderRow("Smoothing Cutoff", value: $vm.editingPreset.output.smoothingHz, range: 0...250, format: "%.0f Hz")
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    private var pedalsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Pedal Axis Mapping & Calibration", systemImage: "pedal.accelerator")
                    .font(.headline)
                Spacer()
                Button("Use Logitech G29 / G920 Defaults") {
                    vm.editingPreset.pedals = .logitechG29G920
                    vm.applyEditingPresetLive()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            HStack(spacing: 16) {
                Picker("Pedal Profile", selection: $vm.editingPreset.pedals.profile) {
                    ForEach(PedalMappingProfile.allCases) { profile in
                        Text(profile.title).tag(profile)
                    }
                }
                .frame(maxWidth: 360)
                .onChange(of: vm.editingPreset.pedals.profile) { _, newProfile in
                    if newProfile == .logitechG29G920 {
                        vm.editingPreset.pedals.throttleSource = .axisY
                        vm.editingPreset.pedals.brakeSource = .axisRz
                        vm.editingPreset.pedals.clutchSource = .auto
                        vm.editingPreset.pedals.invertThrottle = false
                        vm.editingPreset.pedals.invertBrake = false
                        vm.editingPreset.pedals.invertClutch = false
                    }
                    vm.applyEditingPresetLive()
                }

                Spacer()
                Text("Unpressed = 0% • Fully Pressed = 100%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Throttle (Gas) Axis", selection: $vm.editingPreset.pedals.throttleSource) {
                        ForEach(PedalAxisSource.allCases) { src in
                            Text(src.title).tag(src)
                        }
                    }
                    .onChange(of: vm.editingPreset.pedals.throttleSource) { _, _ in vm.applyEditingPresetLive() }

                    Picker("Brake Axis", selection: $vm.editingPreset.pedals.brakeSource) {
                        ForEach(PedalAxisSource.allCases) { src in
                            Text(src.title).tag(src)
                        }
                    }
                    .onChange(of: vm.editingPreset.pedals.brakeSource) { _, _ in vm.applyEditingPresetLive() }

                    Picker("Clutch Axis", selection: $vm.editingPreset.pedals.clutchSource) {
                        ForEach(PedalAxisSource.allCases) { src in
                            Text(src.title).tag(src)
                        }
                    }
                    .onChange(of: vm.editingPreset.pedals.clutchSource) { _, _ in vm.applyEditingPresetLive() }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        Toggle("Invert Throttle", isOn: $vm.editingPreset.pedals.invertThrottle)
                            .onChange(of: vm.editingPreset.pedals.invertThrottle) { _, _ in vm.applyEditingPresetLive() }
                        Toggle("Invert Brake", isOn: $vm.editingPreset.pedals.invertBrake)
                            .onChange(of: vm.editingPreset.pedals.invertBrake) { _, _ in vm.applyEditingPresetLive() }
                        Toggle("Invert Clutch", isOn: $vm.editingPreset.pedals.invertClutch)
                            .onChange(of: vm.editingPreset.pedals.invertClutch) { _, _ in vm.applyEditingPresetLive() }
                    }
                    sliderRow("Resting Deadzone (Min)", value: $vm.editingPreset.pedals.minDeadzone, range: 0...0.20, format: "%.1f%%", scale: 100)
                    sliderRow("Full-Travel Deadzone (Max)", value: $vm.editingPreset.pedals.maxDeadzone, range: 0...0.20, format: "%.1f%%", scale: 100)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var advancedHapticCurveCard: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Advanced Haptic Frequency Filtering", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Text("Low-pass and band-pass filter cutoffs for road texture suspension velocity and curb sawtooth harmonics.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                sliderRow("Road Texture Low-Pass", value: $vm.editingPreset.haptics.roadTextureLowPassHz, range: 10...200, format: "%.0f Hz")
                sliderRow("Curbs & Rumble Low-Pass", value: $vm.editingPreset.haptics.curbsLowPassHz, range: 10...200, format: "%.0f Hz")
                sliderRow("Road Texture BPF Center", value: $vm.editingPreset.haptics.roadTexture.frequencyHz, range: 0...120, format: "%.0f Hz")
                sliderRow("Curbs Base Frequency", value: $vm.editingPreset.haptics.curbs.frequencyHz, range: 15...120, format: "%.0f Hz")
                Divider()
                sliderRow("Response Curve Gamma", value: $vm.editingPreset.telemetryForce.responseCurveGamma, range: 0.4...2.5, format: "%.2f γ")
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Live Torque Response Curve", systemImage: "chart.xyaxis.line")
                        .font(.headline)
                    Spacer()
                    Text("Output vs. Telemetry Input")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                ResponseCurveGraphView(
                    preset: vm.editingPreset,
                    liveInput: min(1.0, abs(vm.snapshot.requestedTorque)),
                    liveOutput: min(1.0, abs(vm.snapshot.outputTorque))
                )
                .frame(height: 155)

                HStack {
                    Text(String(format: "Gamma: %.2f • Knee: %.0f%% • Ceiling: %.0f%%",
                                vm.editingPreset.telemetryForce.responseCurveGamma,
                                vm.editingPreset.output.softKnee * 100,
                                vm.editingPreset.output.torqueCeiling * 100))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "Live In: %.0f%% → Out: %.0f%%",
                                min(1.0, abs(vm.snapshot.requestedTorque)) * 100,
                                min(1.0, abs(vm.snapshot.outputTorque)) * 100))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.cyan)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    private var nativeAndTelemetryCard: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Native DirectInput8 Bridge Gains", systemImage: "cable.connector")
                    .font(.headline)
                sliderRow("Overall Native Gain", value: $vm.editingPreset.native.gain, range: 0...2, format: "%.0f%%", scale: 100)
                sliderRow("Constant / Ramp Gain", value: $vm.editingPreset.native.constantGain, range: 0...2, format: "%.0f%%", scale: 100)
                sliderRow("Periodic Rumble Gain", value: $vm.editingPreset.native.periodicGain, range: 0...2, format: "%.0f%%", scale: 100)
                sliderRow("Condition (Spring/Damper)", value: $vm.editingPreset.native.conditionGain, range: 0...2, format: "%.0f%%", scale: 100)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

            VStack(alignment: .leading, spacing: 10) {
                Label("Telemetry Steering Synthesis (SAT)", systemImage: "road.lanes")
                    .font(.headline)
                sliderRow("Self-Aligning Torque (SAT)", value: $vm.editingPreset.telemetryForce.aligningTorqueGain, range: 0...2, format: "%.0f%%", scale: 100)
                sliderRow("Understeer Lightening", value: $vm.editingPreset.telemetryForce.understeerLightening, range: 0...1, format: "%.0f%%", scale: 100)
                sliderRow("Peak Slip Angle", value: $vm.editingPreset.telemetryForce.peakSlipAngleDegrees, range: 2...14, format: "%.1f°")
                sliderRow("Speed Centering Weight", value: $vm.editingPreset.telemetryForce.speedWeighting, range: 0...1, format: "%.0f%%", scale: 100)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    private var hapticsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("9-Layer Telemetry Haptics Synthesizer", systemImage: "waveform")
                    .font(.headline)
                Spacer()
                Toggle("Enable Haptics", isOn: $vm.editingPreset.haptics.enabled)
                    .onChange(of: vm.editingPreset.haptics.enabled) { _, _ in vm.applyEditingPresetLive() }
            }
            sliderRow("Haptics Master Gain", value: $vm.editingPreset.haptics.masterGain, range: 0...2, format: "%.0f%%", scale: 100)
            Divider()
            sliderRow("1. Rumble Strips & Kerbs", value: $vm.editingPreset.haptics.curbs.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("2. Road Texture (Suspension BPF)", value: $vm.editingPreset.haptics.roadTexture.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("3. Off-Track Grass & Gravel", value: $vm.editingPreset.haptics.offTrack.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("4. ABS Braking Pulse", value: $vm.editingPreset.haptics.absVibration.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("5. Rear Traction Slip", value: $vm.editingPreset.haptics.tractionSlip.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("6. Front Wheel Lock-Up", value: $vm.editingPreset.haptics.wheelLock.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("7. Gear Shift Thump", value: $vm.editingPreset.haptics.gearShift.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("8. Collision Impacts", value: $vm.editingPreset.haptics.impacts.gain, range: 0...2, format: "%.0f%%", scale: 100)
            sliderRow("9. Engine RPM Vibration", value: $vm.editingPreset.haptics.engine.gain, range: 0...2, format: "%.0f%%", scale: 100)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: String,
        scale: Double = 1.0
    ) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .frame(width: 175, alignment: .leading)
            Slider(value: value, in: range)
                .onChange(of: value.wrappedValue) { _, _ in
                    vm.applyEditingPresetLive()
                }
            Text(String(format: format, value.wrappedValue * scale))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 56, alignment: .trailing)
        }
    }
}

/// Interactive response curve plot showing wheel Torque Output (Y) vs. normalized Telemetry Input (X).
struct ResponseCurveGraphView: View {
    let preset: Preset
    let liveInput: Double
    let liveOutput: Double

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(Color.black.opacity(0.24)))

            // Grid lines (25%, 50%, 75%)
            for step in 1...3 {
                let frac = CGFloat(step) * 0.25
                var grid = Path()
                grid.move(to: CGPoint(x: w * frac, y: 0))
                grid.addLine(to: CGPoint(x: w * frac, y: h))
                grid.move(to: CGPoint(x: 0, y: h * frac))
                grid.addLine(to: CGPoint(x: w, y: h * frac))
                context.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 1)
            }

            // 1:1 Linear reference diagonal
            var diag = Path()
            diag.move(to: CGPoint(x: 0, y: h))
            diag.addLine(to: CGPoint(x: w, y: 0))
            context.stroke(diag, with: .color(.secondary.opacity(0.32)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

            // Torque Ceiling horizontal line
            let ceilingY = h * CGFloat(1.0 - min(1.0, max(0.05, preset.output.torqueCeiling)))
            var ceilingPath = Path()
            ceilingPath.move(to: CGPoint(x: 0, y: ceilingY))
            ceilingPath.addLine(to: CGPoint(x: w, y: ceilingY))
            context.stroke(ceilingPath, with: .color(.orange.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            // Evaluate response curve across 64 samples
            let samples = 64
            var curvePath = Path()
            var fillPath = Path()
            fillPath.move(to: CGPoint(x: 0, y: h))

            for i in 0...samples {
                let xNorm = Double(i) / Double(samples)
                let eval = HapticsEngine.evaluateResponseCurve(input: xNorm, preset: preset)
                let pt = CGPoint(x: CGFloat(xNorm) * w, y: (1.0 - CGFloat(eval.limited)) * h)
                if i == 0 {
                    curvePath.move(to: pt)
                } else {
                    curvePath.addLine(to: pt)
                }
                fillPath.addLine(to: pt)
            }
            fillPath.addLine(to: CGPoint(x: w, y: h))
            fillPath.closeSubpath()

            context.fill(fillPath, with: .color(.cyan.opacity(0.16)))
            context.stroke(curvePath, with: .color(.cyan), lineWidth: 2.2)

            // Live operating point marker
            let liveX = CGFloat(min(1.0, max(0.0, liveInput))) * w
            let liveY = (1.0 - CGFloat(min(1.0, max(0.0, liveOutput)))) * h
            let dotRect = CGRect(x: liveX - 5, y: liveY - 5, width: 10, height: 10)
            context.fill(Path(ellipseIn: dotRect), with: .color(.green))
            context.stroke(Path(ellipseIn: dotRect), with: .color(.white), lineWidth: 1.5)
        }
    }
}
