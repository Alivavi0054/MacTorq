import Foundation
import MacTorqCore

let coreSuites: [TestSuite] = [
    TestSuite("Util.ByteReader", [
        test("reads little-endian integers and floats") { t in
            var w = ByteWriter()
            w.u8(0xAB); w.u16(0x1234); w.i32(-5); w.f32(1.5); w.u64(0x0102_0304_0506_0708)
            w.fixedString("F1", length: 4)
            try w.bytes.withUnsafeBytes { raw in
                var r = ByteReader(raw)
                t.equal(try r.u8(), 0xAB)
                t.equal(try r.u16(), 0x1234)
                t.equal(try r.i32(), -5)
                t.equal(try r.f32(), 1.5)
                t.equal(try r.u64(), 0x0102_0304_0506_0708)
                t.equal(try r.fixedString(4), "F1")
                t.equal(r.remaining, 0)
                t.throwsError({ _ = try r.u8() })
            }
        },
    ]),
    TestSuite("FFB.TorqueLimiter", [
        test("never exceeds the ceiling and flags clipping") { t in
            var s = TorqueLimiterSettings()
            s.masterGain = 1
            s.torqueCeiling = 0.6
            s.slewRatePerSecond = 0
            var lim = TorqueLimiter(settings: s)
            var maxOut = 0.0
            var clipped = false
            for i in 0..<2000 {
                let x = 3 * sin(Double(i) * 0.05)
                let o = lim.process(x, dt: 0.001, sourceFresh: true)
                maxOut = max(maxOut, abs(o.command))
                clipped = clipped || o.clipped
            }
            t.expect(maxOut <= 0.6 + 1e-12, "max \(maxOut)")
            t.expect(clipped)
        },
        test("soft clip is continuous at the knee and monotonic") { t in
            let k = 0.8, c = 1.0
            t.near(TorqueLimiter.softClip(0.8, knee: k, ceiling: c), 0.8)
            t.near(TorqueLimiter.softClip(0.80001, knee: k, ceiling: c), 0.80001, tolerance: 1e-6)
            var prev = -Double.infinity
            for i in 0...400 {
                let y = TorqueLimiter.softClip(Double(i) / 100, knee: k, ceiling: c)
                t.expect(y >= prev && y < c)
                prev = y
            }
        },
        test("NaN input produces zero output") { t in
            var lim = TorqueLimiter()
            t.equal(lim.process(.nan, dt: 0.001, sourceFresh: true).command, 0)
        },
        test("stale source fades torque to zero") { t in
            var s = TorqueLimiterSettings()
            s.masterGain = 1
            s.slewRatePerSecond = 0
            s.staleTimeoutMs = 100
            var lim = TorqueLimiter(settings: s)
            _ = lim.process(0.5, dt: 0.001, sourceFresh: true)
            var out = 1.0
            for _ in 0..<150 { out = lim.process(0.5, dt: 0.001, sourceFresh: false).command }
            t.near(out, 0, tolerance: 1e-9)
        },
        test("slew limiting bounds the per-sample change") { t in
            var s = TorqueLimiterSettings()
            s.masterGain = 1
            s.slewRatePerSecond = 10
            var lim = TorqueLimiter(settings: s)
            let o = lim.process(1, dt: 0.001, sourceFresh: true)
            t.near(o.command, 0.01, tolerance: 1e-9)
        },
    ]),
    TestSuite("FFB.DirectInputEffects", [
        test("constant force respects gain and projection") { t in
            var p = DIEffectParameters(type: .constantForce)
            p.constantMagnitude = 5000
            p.gain = 5000
            p.axisProjection = -1
            var slot = DIEffectSlot(id: 1, params: p)
            slot.playing = true
            let f = DIEffectMath.force(of: slot, nowNs: 1_000_000, wheel: WheelState(), scaling: ConditionScaling(), halfRangeDegrees: 450)
            t.near(try t.unwrap(f), -0.25)
        },
        test("spring opposes displacement and saturates") { t in
            var p = DIEffectParameters(type: .spring)
            p.condition = DICondition(offset: 0, positiveCoefficient: 10_000, negativeCoefficient: 10_000,
                                      positiveSaturation: 3000, negativeSaturation: 3000, deadBand: 0)
            var slot = DIEffectSlot(id: 1, params: p)
            slot.playing = true
            var w = WheelState()
            w.angleDegrees = 45
            let f1 = try t.unwrap(DIEffectMath.force(of: slot, nowNs: 0, wheel: w, scaling: ConditionScaling(), halfRangeDegrees: 450))
            t.near(f1, -0.1)
            w.angleDegrees = -400
            let f2 = try t.unwrap(DIEffectMath.force(of: slot, nowNs: 0, wheel: w, scaling: ConditionScaling(), halfRangeDegrees: 450))
            t.near(f2, 0.3)
        },
        test("dead band suppresses small displacement") { t in
            let c = DICondition(offset: 0, positiveCoefficient: 10_000, negativeCoefficient: 10_000, deadBand: 1000)
            t.near(DIEffectMath.conditionForce(c, metric: 0.05), 0)
            t.near(DIEffectMath.conditionForce(c, metric: 0.2), -0.1)
        },
        test("finite effect finishes after duration x iterations") { t in
            var p = DIEffectParameters(type: .constantForce)
            p.constantMagnitude = 10_000
            p.durationUs = 1000
            var slot = DIEffectSlot(id: 1, params: p)
            slot.playing = true
            slot.iterations = 2
            t.expect(DIEffectMath.force(of: slot, nowNs: 1_500_000, wheel: WheelState(), scaling: ConditionScaling(), halfRangeDegrees: 450) != nil)
            t.expect(DIEffectMath.force(of: slot, nowNs: 2_500_000, wheel: WheelState(), scaling: ConditionScaling(), halfRangeDegrees: 450) == nil)
        },
        test("envelope attack ramps from attack level to sustain") { t in
            let env = DIEnvelope(attackLevel: 0, attackTimeUs: 1000, fadeLevel: 0, fadeTimeUs: 0)
            t.near(DIEffectMath.envelopeLevel(env, sustain: 10_000, elapsedUs: 500, durationUs: .max), 5000)
            t.near(DIEffectMath.envelopeLevel(env, sustain: 10_000, elapsedUs: 2000, durationUs: .max), 10_000)
        },
        test("sine period and phase") { t in
            var p = DIEffectParameters(type: .sine)
            p.periodicMagnitude = 10_000
            p.periodicPeriodUs = 4000
            p.periodicPhase = 9000 // 90 degrees -> starts at peak
            var slot = DIEffectSlot(id: 1, params: p)
            slot.playing = true
            let f = try t.unwrap(DIEffectMath.force(of: slot, nowNs: 0, wheel: WheelState(), scaling: ConditionScaling(), halfRangeDegrees: 450))
            t.near(f, 1, tolerance: 1e-9)
        },
        test("store solo start stops other effects") { t in
            let store = DIEffectStore()
            var p = DIEffectParameters(type: .constantForce)
            p.constantMagnitude = 1000
            store.upsert(id: 1, params: p, nowNs: 0)
            store.upsert(id: 2, params: p, nowNs: 0)
            store.start(id: 1, iterations: 1, solo: false, nowNs: 0)
            store.start(id: 2, iterations: 1, solo: true, nowNs: 0)
            t.equal(store.playingCount, 1)
            let r = store.render(nowNs: 10, wheel: WheelState(), scaling: ConditionScaling(), halfRangeDegrees: 450)
            t.near(r.total, 0.1)
        },
    ]),
    TestSuite("Bridge.Protocol", [
        test("effect set round-trips byte-exactly with the C layout") { t in
            var p = DIEffectParameters(type: .spring)
            p.gain = 8000
            p.durationUs = BridgeProtocol.infinite
            p.axisProjection = -1
            p.condition = DICondition(offset: -100, positiveCoefficient: 4000, negativeCoefficient: 3000,
                                      positiveSaturation: 9000, negativeSaturation: 8000, deadBand: 50)
            p.envelope = DIEnvelope(attackLevel: 1, attackTimeUs: 2, fadeLevel: 3, fadeTimeUs: 4)
            let msg = BridgeProtocol.Message.effectSet(.init(effectID: 7, flags: [.start], iterations: 1, params: p))
            let bytes = BridgeProtocol.encode(msg, sequence: 42, processID: 1234, timestampUs: 99)
            t.equal(bytes.count, BridgeProtocol.headerSize + BridgeProtocol.effectSetSize)
            t.equal(Array(bytes[0..<4]), Array("MTQB".utf8))
            let (h, decoded) = try BridgeProtocol.decode(bytes)
            t.equal(h.sequence, 42)
            t.equal(h.processID, 1234)
            guard case let .effectSet(e) = decoded else { return t.fail("wrong message \(decoded)") }
            t.equal(e.params, p)
            t.expect(e.flags.contains(.start) && e.flags.contains(.hasEnvelope))
        },
        test("hello round-trips and truncates long names") { t in
            let hello = BridgeProtocol.Hello(vendorID: 0x046D, productID: 0xC24F, is64Bit: true, wideAPI: true,
                                             proxyVersion: 0x010000, exeName: "F1_25.exe",
                                             deviceName: String(repeating: "x", count: 100))
            let bytes = BridgeProtocol.encode(.hello(hello), sequence: 1)
            t.equal(bytes.count, 24 + 140)
            guard case let .hello(h) = try BridgeProtocol.decode(bytes).1 else { return t.fail("not hello") }
            t.equal(h.exeName, "F1_25.exe")
            t.equal(h.deviceName.count, 63)
            t.equal(h.proxyVersionString, "1.0.0")
        },
        test("rejects malformed datagrams") { t in
            t.throwsError({ _ = try BridgeProtocol.decode([UInt8](repeating: 0, count: 10)) })
            var bad = BridgeProtocol.encode(.goodbye, sequence: 1)
            bad[0] = 0
            t.throwsError({ _ = try BridgeProtocol.decode(bad) })
            let short = Array(BridgeProtocol.encode(.effectStop(id: 3), sequence: 1).prefix(26))
            t.throwsError({ _ = try BridgeProtocol.decode(short) })
        },
    ]),
]
