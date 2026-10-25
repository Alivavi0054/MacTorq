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
