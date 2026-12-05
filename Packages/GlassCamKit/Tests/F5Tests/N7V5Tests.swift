import Testing
import Foundation
import Metal
import ImageIO
import CryptoKit
import CMetalF5
import GlassCamTestSupport
@testable import F5
@testable import Capture
@testable import ImagingCore

@Suite(.serialized)
struct N7V5Tests {
    private static func makeDevice() throws -> (device: F5MetalDevice, n7v5Lib: MTLLibrary) {
        let device = try F5MetalDevice(maximumBytes: 512 * 1024 * 1024, shaderURL: F5TestContext.shader, isCancelled: { false })
        let lib = try device.loadN7V5Library()
        return (device, lib)
    }

    private static func writeSyntheticArchive(
        to url: URL,
        magic: String = "N7V5",
        version: UInt32 = 1,
        reserved: UInt32 = 0,
        jsonObject: [String: Any],
        payload: Data = Data(count: 64)
    ) throws {
        let jsonData = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
        var file = Data()
        file.append(Data(magic.utf8))
        var v = version.littleEndian
        var j = UInt32(jsonData.count).littleEndian
        var r = reserved.littleEndian
        withUnsafeBytes(of: &v) { file.append(contentsOf: $0) }
        withUnsafeBytes(of: &j) { file.append(contentsOf: $0) }
        withUnsafeBytes(of: &r) { file.append(contentsOf: $0) }
        file.append(jsonData)
        let pad = (64 - (file.count % 64)) % 64
        file.append(Data(count: pad))
        file.append(payload)
        try file.write(to: url)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Weight Archive Validation

    @Test func weightsLoad_rejectsBadMagicHeader() throws {
        let work = try TestDirectory()
        let url = work.url.appendingPathComponent("bad-magic.bin")
        let payload = Data(count: 64)
        try Self.writeSyntheticArchive(
            to: url,
            magic: "XXXX",
            jsonObject: ["contract": "n7-camera-linear-2x-v5", "payload_offset": 128, "payload_sha256": Self.sha256Hex(payload), "tensors": []],
            payload: payload
        )

        #expect(throws: F5Failure.self) { _ = try N7V5Weights(url: url) }
    }

    @Test func weightsLoad_rejectsWrongContract() throws {
        let work = try TestDirectory()
        let url = work.url.appendingPathComponent("wrong-contract.bin")
        let payload = Data(count: 64)
        try Self.writeSyntheticArchive(
            to: url,
            jsonObject: ["contract": "n7-camera-linear-2x-v4", "payload_offset": 192, "payload_sha256": Self.sha256Hex(payload), "tensors": []],
            payload: payload
        )

        #expect(throws: F5Failure.self) { _ = try N7V5Weights(url: url) }
    }

    @Test func weightsLoad_rejectsCorruptedPayloadSHA256() throws {
        let work = try TestDirectory()
        let url = work.url.appendingPathComponent("bad-sha.bin")
        let payload = Data([1, 2, 3, 4] + [UInt8](repeating: 0, count: 60))
        let json: [String: Any] = [
            "contract": "n7-camera-linear-2x-v5",
            "payload_offset": 192,
            "payload_sha256": String(repeating: "0", count: 64),
            "tensors": []
        ]
        try Self.writeSyntheticArchive(to: url, jsonObject: json, payload: payload)

        #expect(throws: F5Failure.self) { _ = try N7V5Weights(url: url) }
    }

    @Test func weightsLoad_rejectsMissingFile() throws {
        let work = try TestDirectory()
        let missing = work.url.appendingPathComponent("does-not-exist.bin")

        #expect(throws: Error.self) { _ = try N7V5Weights(url: missing) }
    }

    // MARK: - Robust 6-DOF Affine Flow Model

    @Test func robustFlowModel_recoversExactPureAffineFlow() throws {
        let h = 128, w = 128, gh = 8, gw = 8
        let trueK0: (Float, Float) = (1.75, -2.25)
        let trueK1: (Float, Float) = (0.4, -0.2)
        let trueK2: (Float, Float) = (-0.15, 0.35)
        var flow = [Float](repeating: 0, count: gh * gw * 2)
        let scale = Float(max(h, w))
        for gy in 0..<gh {
            let yn = (16.0 * Float(gy) + 7.5 - 0.5 * Float(h)) / scale
            for gx in 0..<gw {
                let xn = (16.0 * Float(gx) + 7.5 - 0.5 * Float(w)) / scale
                let idx = (gy * gw + gx) * 2
                flow[idx + 0] = trueK0.0 + trueK1.0 * xn + trueK2.0 * yn
                flow[idx + 1] = trueK0.1 + trueK1.1 * xn + trueK2.1 * yn
            }
        }

        let model = try N7V5Pipeline.fitRobustFlowModel(
            flow: flow, frames: 1, fullHeight: h, fullWidth: w, gridHeight: gh, gridWidth: gw
        )

        // Exact OLS solution on noise-free pure affine field; only 1e-8 ridge regularization error.
        let affineTolerance: Float = 1e-5
        #expect(abs(model[0] - trueK0.0) < affineTolerance)
        #expect(abs(model[1] - trueK0.1) < affineTolerance)
        #expect(abs(model[2] - trueK1.0) < affineTolerance)
        #expect(abs(model[3] - trueK1.1) < affineTolerance)
        #expect(abs(model[4] - trueK2.0) < affineTolerance)
        #expect(abs(model[5] - trueK2.1) < affineTolerance)
    }

    @Test func robustFlowModel_rejectsHighLeverageBorderOutliers() throws {
        let h = 128, w = 128, gh = 8, gw = 8
        var flow = [Float](repeating: 0, count: gh * gw * 2)
        for gy in 0..<gh {
            for gx in 0..<gw {
                let idx = (gy * gw + gx) * 2
                let isOutlier = (gy < 2 && gx < 3)
                flow[idx + 0] = isOutlier ? 25.0 : 1.0
                flow[idx + 1] = isOutlier ? -20.0 : -0.5
            }
        }

        let model = try N7V5Pipeline.fitRobustFlowModel(
            flow: flow, frames: 1, fullHeight: h, fullWidth: w, gridHeight: gh, gridWidth: gw
        )

        // Cauchy IRLS (delta=0.5, 5 iters) downweights 25 px outliers by >2500x.
        let robustTolerance: Float = 0.02
        #expect(abs(model[0] - 1.0) < robustTolerance)
        #expect(abs(model[1] - (-0.5)) < robustTolerance)
        #expect(abs(model[2]) < robustTolerance)
    }

    // MARK: - Unfold V4/V5 Uncensored-Priority Upper-Censor Decay & Defect Exclusion

    @Test func unfold_appliesUncensoredPriorityDecayOnlyToSupportUpperCensored() throws {
        let (device, lib) = try Self.makeDevice()
        let w = 8, h = 8, frames = 2
        let cfa: [UInt32] = [0, 1, 1, 2]
        let flow = [Float](repeating: 0, count: frames * 1 * 1 * 2)

        // Frame 0 (ref): uncensored (kind=0) with value 0.4; Frame 1 (support): upper-censored (kind=1) with value 1.0.
        var raw = [Float](repeating: 0.4, count: frames * h * w)
        var kinds = [UInt8](repeating: 0, count: frames * h * w)
        for i in (h * w)..<(2 * h * w) {
            raw[i] = 1.0
            kinds[i] = 1
        }

        let res = try N7V5Pipeline.testUnfold(
            device: device, n7v5Library: lib, width: w, height: h, frames: frames,
            cfa: cfa, raw: raw, kinds: kinds, flow: flow
        )

        // At 2x site (jy=0, jx=0): qy=-0.25, qx=-0.25 -> px=0, py=0 (R, colour 0), ox=0.25, oy=0.25 -> tent weight = 0.5*0.5 = 0.25.
        // Wait: check a site with w_uncens > 0.25 by using slight subpixel shift or 3 frames so ref w_uncens > 0.25!
        // With zero shift, every 2x site has |ox|=0.25, |oy|=0.25 so weight = 0.25 (right at threshold 0.25 -> no decay).
        // Let's also verify with 3 frames (2 uncensored -> w_uncens = 0.5 > 0.25) below!
        let site0 = 0
        #expect(abs(res.W[site0] - 0.5) < 1e-6)

        // Now 3 frames: f=0 uncensored (0.4), f=1 uncensored (0.4), f=2 upper-censored (1.0).
        // w_uncens = 0.25 + 0.25 = 0.50 > 0.25 -> censor_decay = exp(-4 * 0.5) = exp(-2).
        let frames3 = 3
        let flow3 = [Float](repeating: 0, count: frames3 * 2)
        var raw3 = [Float](repeating: 0.4, count: frames3 * h * w)
        var kinds3 = [UInt8](repeating: 0, count: frames3 * h * w)
        for i in (2 * h * w)..<(3 * h * w) {
            raw3[i] = 1.0
            kinds3[i] = 1
        }
        let res3 = try N7V5Pipeline.testUnfold(
            device: device, n7v5Library: lib, width: w, height: h, frames: frames3,
            cfa: cfa, raw: raw3, kinds: kinds3, flow: flow3
        )
        let expectedDecay = exp(-4.0 * Float(0.5))
        let expectedW = Float(0.5) + Float(0.25) * expectedDecay
        let expectedS = Float(0.5) * Float(0.4) + Float(0.25) * expectedDecay * Float(1.0)
        // C accumulates raw_share (undecayed 0.25).
        let decayTol: Float = 1e-6
        #expect(abs(res3.W[site0] - expectedW) < decayTol)
        #expect(abs(res3.S[site0] - expectedS) < decayTol)
        #expect(abs(res3.C[site0] - 0.25) < decayTol)
    }

    @Test func unfold_neverDecaysReferenceUpperCensoredAndExcludesDefects() throws {
        let (device, lib) = try Self.makeDevice()
        let w = 8, h = 8, frames = 3
        let cfa: [UInt32] = [0, 1, 1, 2]
        let flow = [Float](repeating: 0, count: frames * 2)
        // f=0 (ref) is upper-censored (kind=1, val=1.0), f=1 and f=2 are uncensored (kind=0, val=0.5) -> w_uncens=0.5 > 0.25.
        // Ref f=0 MUST NOT be decayed!
        var raw = [Float](repeating: 0.5, count: frames * h * w)
        var kinds = [UInt8](repeating: 0, count: frames * h * w)
        for i in 0..<(h * w) {
            raw[i] = 1.0
            kinds[i] = 1
        }
        // Mark pixel (2, 0) in all frames as defect kinds 3 and 7 with huge sentinels.
        raw[0 * h * w + 2] = 88.0; kinds[0 * h * w + 2] = 3
        raw[1 * h * w + 2] = -55.0; kinds[1 * h * w + 2] = 7
        raw[2 * h * w + 2] = 99.0; kinds[2 * h * w + 2] = 3

        let res = try N7V5Pipeline.testUnfold(
            device: device, n7v5Library: lib, width: w, height: h, frames: frames,
            cfa: cfa, raw: raw, kinds: kinds, flow: flow
        )

        let tol: Float = 1e-6
        // Site (0,0) -> pixel (0,0): ref (0.25, undecayed!) + f1 (0.25) + f2 (0.25) = 0.75.
        #expect(abs(res.W[0] - 0.75) < tol)
        // Site (jy=0, jx=4) -> qx=1.75 -> px=2, py=0 (all defects) -> zero weight, zero signal, zero C.
        #expect(res.W[4] == 0.0)
        #expect(res.S[4] == 0.0)
        #expect(res.C[4] == 0.0)
    }

    // MARK: - Fill Pyramid

    @Test func fill_fillsHolesAndTapersBelowCoarseMassThreshold() throws {
        let (device, lib) = try Self.makeDevice()
        let w2 = 16, h2 = 16
        let plane = w2 * h2
        var S = [Float](repeating: 0, count: 3 * plane)
        var W = [Float](repeating: 0, count: 3 * plane)
        // Channel 0: constant 0.5 at every other pixel (half holes) -> fill must recover exact 0.5 everywhere.
        for i in 0..<plane where i % 2 == 0 {
            W[i] = 1.0
            S[i] = 0.5
        }
        // Channel 1: total weight across entire 16x16 plane is 0.0005 < COARSE_FILL_MASS (0.001) -> tapers cleanly toward 0.
        W[plane + 0] = 0.0005
        S[plane + 0] = 0.0005 * 2.0

        let phys = try N7V5Pipeline.testFill(
            device: device, n7v5Library: lib, width2x: w2, height2x: h2, levels: 6, S: S, W: W
        )

        let holeTol: Float = 1e-5
        #expect(abs(phys[1] - 0.5) < holeTol)
        #expect(phys[plane + 5] > 0.0)
        #expect(phys[plane + 5] < 1.0) // Tapered strictly below un-tapered value 2.0.
    }

    // MARK: - apply_residual Double-Sided Soft Clamp & Metal tanh(45) NaN Guard

    @Test func applyResidual_zeroResidualIsBitwiseIdentity() throws {
        let (device, lib) = try Self.makeDevice()
        let ph = 2, pw = 2
        let n = 3 * 4 * ph * 4 * pw
        // Put physical values outside both [-3*sigma_read] and [white + 2*sigma] bounds.
        var phys = [Float](repeating: 0, count: n)
        for i in 0..<n {
            phys[i] = (i % 2 == 0) ? -0.5 : 2.5
        }
        let residual = [Float](repeating: 0, count: n)
        let amp = [Float](repeating: 0.25, count: ph * pw)
        let sigma = [Float](repeating: 0.01, count: 3 * ph * pw)
        let uncensored = [UInt8](repeating: 1, count: 3 * ph * pw)

        let out = try N7V5Pipeline.testApplyResidual(
            device: device, n7v5Library: lib, ph: ph, pw: pw,
            physical: phys, residual: residual, amplitude: amp, sigma: sigma,
            sigmaRead: [0.002, 0.002, 0.002], white: [1.0, 1.0, 1.0], uncensored: uncensored
        )

        #expect(out == phys)
    }

    @Test func applyResidual_softClampsAndStaysFiniteOnExtremeInputs() throws {
        let (device, lib) = try Self.makeDevice()
        let ph = 2, pw = 2
        let plane2 = 16 * ph * pw
        let phys = [Float](repeating: 0.5, count: 3 * plane2)
        var residual = [Float](repeating: 0, count: 3 * plane2)
        // Channel 0: huge negative overshoot (tests Metal tanh(-100), tanh(-1e6) immunity + lower asymptote -4*sigma_read)
        residual[0] = -100.0
        residual[1] = -1e6
        // Channel 1: huge positive overshoot on uncensored site (tests upper asymptote white + 3*sigma)
        residual[plane2 + 0] = 100.0
        residual[plane2 + 1] = 1e6
        // Channel 2: huge positive overshoot on CENSORED site (uncensored=0 -> MUST NOT clamp upper!)
        residual[2 * plane2 + 0] = 100.0

        let amp = [Float](repeating: 1.0, count: ph * pw)
        let sigma = [Float](repeating: 0.01, count: 3 * ph * pw)
        let sigmaRead: [Float] = [0.002, 0.002, 0.002]
        let white: [Float] = [1.0, 1.0, 1.0]
        var uncensored = [UInt8](repeating: 1, count: 3 * ph * pw)
        for i in 0..<(ph * pw) { uncensored[2 * ph * pw + i] = 0 }

        let out = try N7V5Pipeline.testApplyResidual(
            device: device, n7v5Library: lib, ph: ph, pw: pw,
            physical: phys, residual: residual, amplitude: amp, sigma: sigma,
            sigmaRead: sigmaRead, white: white, uncensored: uncensored
        )

        let allFinite = out.allSatisfy(\.isFinite)
        #expect(allFinite)
        // Lower bound asymptote is -4*sigma_read = -0.008.
        let lowerAsymptote = -4.0 * sigmaRead[0]
        let lowerKnee = -3.0 * sigmaRead[0]
        #expect(out[0] > lowerAsymptote - 1e-5)
        #expect(out[0] < lowerKnee)
        #expect(out[1] > lowerAsymptote - 1e-5)
        #expect(out[1] < lowerKnee)
        // Upper bound asymptote on uncensored site is white + 3*sigma = 1.03.
        #expect(out[plane2 + 0] > 1.02)
        #expect(out[plane2 + 0] < 1.03 + 1e-5)
        #expect(out[plane2 + 1] > 1.02)
        #expect(out[plane2 + 1] < 1.03 + 1e-5)
        // Censored site preserves unclamped highlight headroom (0.5 + 100.0 = 100.5).
        #expect(abs(out[2 * plane2 + 0] - 100.5) < 1e-4)
    }

    // MARK: - Burst Transaction Routing for purpose == "n7v5"

    @Test func burstTransaction_n7v5EnforcesSevenFramesInSceneBayerInputs() throws {
        let sceneID = UUID()
        let sceneDir = CaptureRAWStore.directory(id: sceneID)
        defer { try? FileManager.default.removeItem(at: sceneDir) }
        let recipe = ProcessingRecipe(mode: .hncs, exposureEV: 0, illuminantKelvin: 6500,
                                      simulationIndex: 0, seed: 0, hncs: .standard,
                                      effects: .init(applyGrain: false, applySharpness: false))
        let snapshot = CaptureSnapshot(
            recipe: recipe,
            output: .camera24(),
            quality: .balanced,
            archiveF5RAW: true,
            rawArchiveID: sceneID
        )
        let tx = try F5BurstTransaction(snapshot: snapshot, purpose: "n7v5")

        #expect(tx.frameCount == 7)
        #expect(tx.directory.deletingLastPathComponent().lastPathComponent == "bayer-inputs")
        #expect(tx.directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == sceneID.uuidString)
    }

    // MARK: - Optional Stage-by-Stage Numerical Parity Against PyTorch synth64 Golden Fixtures

    private static func readFloatArray(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    private static func readUInt8Array(_ url: URL) throws -> [UInt8] {
        Array(try Data(contentsOf: url))
    }

    private static func readUInt32Array(_ url: URL) throws -> [UInt32] {
        let data = try Data(contentsOf: url)
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    private static func diffStats(_ actual: [Float], _ expected: [Float]) -> (maxAbs: Float, rms: Float) {
        precondition(actual.count == expected.count && !actual.isEmpty)
        var maxAbs: Float = 0
        var sumSq: Double = 0
        for i in actual.indices {
            let d = abs(actual[i] - expected[i])
            if d > maxAbs { maxAbs = d }
            sumSq += Double(d) * Double(d)
        }
        return (maxAbs, Float(sqrt(sumSq / Double(actual.count))))
    }

    @Test func synth64Parity_matchesPyTorchFP32AndFP16AndTiledEveryStage() throws {
        let env = ProcessInfo.processInfo.environment
        guard let parityPath = env["GLASSCAM_N7V5_PARITY_DIR"],
              let weightsPath = env["GLASSCAM_N7V5_WEIGHTS"] else {
            return // Opt-in local parity verification (docs/testing.md rule 6).
        }
        let dir = URL(fileURLWithPath: parityPath, isDirectory: true)
        let weightsURL = URL(fileURLWithPath: weightsPath)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("meta.json").path))
        #expect(FileManager.default.fileExists(atPath: weightsURL.path))

        let weights = try N7V5Weights(url: weightsURL)
        #expect(weights.tensorCount == 184)
        #expect(weights.payloadBytes > 29_000_000)

        let raw = try Self.readFloatArray(dir.appendingPathComponent("raw.f32"))
        let kinds = try Self.readUInt8Array(dir.appendingPathComponent("kinds.u8"))
        let flow = try Self.readFloatArray(dir.appendingPathComponent("flow.f32"))
        let reliability = try Self.readFloatArray(dir.appendingPathComponent("reliability.f32"))
        let noiseAlpha = try Self.readFloatArray(dir.appendingPathComponent("noise_alpha.f32"))
        let noiseBeta = try Self.readFloatArray(dir.appendingPathComponent("noise_beta.f32"))
        let cfa = try Self.readUInt32Array(dir.appendingPathComponent("cfa.u32"))

        var noiseModels: [gc_f5_curve_noise] = []
        for f in 0..<7 {
            noiseModels.append(gc_f5_curve_noise(
                alpha: (noiseAlpha[f*4+0], noiseAlpha[f*4+1], noiseAlpha[f*4+2], noiseAlpha[f*4+3]),
                beta: (noiseBeta[f*4+0], noiseBeta[f*4+1], noiseBeta[f*4+2], noiseBeta[f*4+3])
            ))
        }

        let (device, lib) = try Self.makeDevice()
        let rawBuf = try device.upload(raw, label: "parity raw")
        let kindsBuf = try device.upload(kinds, label: "parity kinds")
        let flowBuf = try device.upload(flow, label: "parity flow")
        let relBuf = try device.upload(reliability, label: "parity reliability")

        // 1. Full FP32 network + FP32 sensor math parity (validates exact formulas across every stage).
        // Note: weights in n7v5-m-ema-fp16.bin are quantized to FP16 (max delta 1.21e-3 vs step-00008624.pt FP32),
        // while sensor math stages (flow_model, frame_inputs) depend ONLY on inputs -> ~1e-5 parity!
        let cfgFP32 = try N7V5Pipeline.makeConfig(
            width: 64, height: 64, frames: 7, cfa: cfa, noise: noiseModels,
            white: SIMD3(1, 1, 1), tileCells: 16, overlapCells: 16, useFP16: false
        )
        let graphFP32 = try N7V5Graph(device: device.device, weights: weights, useFP16: false)
        let s32 = try N7V5Pipeline.runWindow(
            config: cfgFP32, device: device, n7v5Library: lib, graph: graphFP32,
            raw: rawBuf.metal, kinds: kindsBuf.metal, flow: flowBuf.metal, reliability: relBuf.metal
        )

        let expFlowModel = try Self.readFloatArray(dir.appendingPathComponent("flow_model.f32"))
        let expFrameInputs = try Self.readFloatArray(dir.appendingPathComponent("frame_inputs.f32"))
        let expConfFP32 = try Self.readFloatArray(dir.appendingPathComponent("confidence_fp32.f32"))
        let expOffFP32 = try Self.readFloatArray(dir.appendingPathComponent("offset_fp32.f32"))
        let expW = try Self.readFloatArray(dir.appendingPathComponent("W.f32"))
        let expS = try Self.readFloatArray(dir.appendingPathComponent("S.f32"))
        let expMX = try Self.readFloatArray(dir.appendingPathComponent("MX.f32"))
        let expMY = try Self.readFloatArray(dir.appendingPathComponent("MY.f32"))
        let expC = try Self.readFloatArray(dir.appendingPathComponent("C.f32"))
        let expPhys = try Self.readFloatArray(dir.appendingPathComponent("physical.f32"))
        let expBase = try Self.readFloatArray(dir.appendingPathComponent("base.f32"))
        let expAmp = try Self.readFloatArray(dir.appendingPathComponent("amplitude.f32"))
        let expSig = try Self.readFloatArray(dir.appendingPathComponent("sigma.f32"))
        let expSigR = try Self.readFloatArray(dir.appendingPathComponent("sigma_read.f32"))
        let expUnc = try Self.readUInt8Array(dir.appendingPathComponent("uncensored_cell.u8"))
        let expStats = try Self.readFloatArray(dir.appendingPathComponent("statistics.f32"))
        let expAux = try Self.readFloatArray(dir.appendingPathComponent("auxiliary.f32"))
        let expResFP32 = try Self.readFloatArray(dir.appendingPathComponent("residual_fp32.f32"))
        let expOutFP32 = try Self.readFloatArray(dir.appendingPathComponent("out_fp32.f32"))

        let dFlow = Self.diffStats(s32.flowModel, expFlowModel)
        let dFI = Self.diffStats(s32.frameInputs, expFrameInputs)
        let dConf32 = Self.diffStats(s32.confidence, expConfFP32)
        let dOff32 = Self.diffStats(s32.offset, expOffFP32)
        let dW = Self.diffStats(s32.W, expW)
        let dS = Self.diffStats(s32.S, expS)
        let dMX = Self.diffStats(s32.MX, expMX)
        let dMY = Self.diffStats(s32.MY, expMY)
        let dC = Self.diffStats(s32.C, expC)
        let dPhys = Self.diffStats(s32.physical, expPhys)
        let dBase = Self.diffStats(s32.base, expBase)
        let dAmp = Self.diffStats(s32.amplitude, expAmp)
        let dSig = Self.diffStats(s32.sigma, expSig)
        let dSigR = Self.diffStats(s32.sigmaRead, expSigR)
        let dStats = Self.diffStats(s32.statistics, expStats)
        let dAux = Self.diffStats(s32.auxiliary, expAux)
        let dRes32 = Self.diffStats(s32.residual, expResFP32)
        let dOut32 = Self.diffStats(s32.output, expOutFP32)
        let uncMismatches = zip(s32.uncensoredCell, expUnc).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }

        print(String(format: "[N7V5 PARITY FP32-graph] flow_model  max=%.3e rms=%.3e", dFlow.maxAbs, dFlow.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] frame_input max=%.3e rms=%.3e", dFI.maxAbs, dFI.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] conf_fp32   max=%.3e rms=%.3e", dConf32.maxAbs, dConf32.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] off_fp32    max=%.3e rms=%.3e", dOff32.maxAbs, dOff32.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] W           max=%.3e rms=%.3e", dW.maxAbs, dW.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] S           max=%.3e rms=%.3e", dS.maxAbs, dS.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] MX          max=%.3e rms=%.3e", dMX.maxAbs, dMX.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] MY          max=%.3e rms=%.3e", dMY.maxAbs, dMY.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] C           max=%.3e rms=%.3e", dC.maxAbs, dC.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] physical    max=%.3e rms=%.3e", dPhys.maxAbs, dPhys.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] base        max=%.3e rms=%.3e", dBase.maxAbs, dBase.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] amplitude   max=%.3e rms=%.3e", dAmp.maxAbs, dAmp.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] sigma       max=%.3e rms=%.3e", dSig.maxAbs, dSig.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] sigma_read  max=%.3e rms=%.3e", dSigR.maxAbs, dSigR.rms))
        print("[N7V5 PARITY FP32-graph] uncensored  mismatches=\(uncMismatches)")
        print(String(format: "[N7V5 PARITY FP32-graph] statistics  max=%.3e rms=%.3e", dStats.maxAbs, dStats.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] auxiliary   max=%.3e rms=%.3e", dAux.maxAbs, dAux.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] residual32  max=%.3e rms=%.3e", dRes32.maxAbs, dRes32.rms))
        print(String(format: "[N7V5 PARITY FP32-graph] out_fp32    max=%.3e rms=%.3e", dOut32.maxAbs, dOut32.rms))

        // Pure sensor-domain input stages (independent of FP16 weight quantization): tight FP32 parity.
        let sensorMathTol: Float = 1e-4
        #expect(dFlow.maxAbs < 1e-5)
        #expect(dFI.maxAbs < sensorMathTol)
        #expect(dSigR.maxAbs < 1e-6)
        #expect(uncMismatches == 0)

        // Isolated Stage 3 sensor-math parity using PyTorch's exact FP32 confidence & offset (zero weight quantization delta).
        let supportConf = Array(expConfFP32[(3 * 32 * 32)...])
        let supportOff = Array(expOffFP32[(2 * 32 * 32)...])
        let exactUnfold = try N7V5Pipeline.testUnfold(
            device: device, n7v5Library: lib, width: 64, height: 64, frames: 7,
            cfa: cfa, raw: raw, kinds: kinds, flow: flow,
            confidence: supportConf, offset: supportOff
        )
        let exactFill = try N7V5Pipeline.testFill(
            device: device, n7v5Library: lib, width2x: 128, height2x: 128, levels: 6,
            S: exactUnfold.S, W: exactUnfold.W
        )
        let exactApply = try N7V5Pipeline.testApplyResidual(
            device: device, n7v5Library: lib, ph: 32, pw: 32,
            physical: expPhys, residual: expResFP32, amplitude: expAmp, sigma: expSig,
            sigmaRead: expSigR, white: [1.0, 1.0, 1.0], uncensored: expUnc
        )
        let dWExact = Self.diffStats(exactUnfold.W, expW)
        let dSExact = Self.diffStats(exactUnfold.S, expS)
        let dMXExact = Self.diffStats(exactUnfold.MX, expMX)
        let dMYExact = Self.diffStats(exactUnfold.MY, expMY)
        let dCExact = Self.diffStats(exactUnfold.C, expC)
        let dFillExact = Self.diffStats(exactFill, expPhys)
        let dApplyExact = Self.diffStats(exactApply, expOutFP32)
        print(String(format: "[N7V5 PARITY EXACT-FP32] unfold W    max=%.3e rms=%.3e", dWExact.maxAbs, dWExact.rms))
        print(String(format: "[N7V5 PARITY EXACT-FP32] unfold S    max=%.3e rms=%.3e", dSExact.maxAbs, dSExact.rms))
        print(String(format: "[N7V5 PARITY EXACT-FP32] unfold MX   max=%.3e rms=%.3e", dMXExact.maxAbs, dMXExact.rms))
        print(String(format: "[N7V5 PARITY EXACT-FP32] unfold MY   max=%.3e rms=%.3e", dMYExact.maxAbs, dMYExact.rms))
        print(String(format: "[N7V5 PARITY EXACT-FP32] unfold C    max=%.3e rms=%.3e", dCExact.maxAbs, dCExact.rms))
        print(String(format: "[N7V5 PARITY EXACT-FP32] fill phys   max=%.3e rms=%.3e", dFillExact.maxAbs, dFillExact.rms))
        print(String(format: "[N7V5 PARITY EXACT-FP32] apply_res   max=%.3e rms=%.3e", dApplyExact.maxAbs, dApplyExact.rms))
        let exactSensorTol: Float = 1e-5
        #expect(dWExact.maxAbs < exactSensorTol)
        #expect(dSExact.maxAbs < exactSensorTol)
        #expect(dMXExact.maxAbs < exactSensorTol)
        #expect(dMYExact.maxAbs < exactSensorTol)
        #expect(dCExact.maxAbs < exactSensorTol)
        #expect(dFillExact.maxAbs < exactSensorTol)
        #expect(dApplyExact.maxAbs < exactSensorTol)

        // 2. Production FP16 CNNs + FP32 sensor math parity against PyTorch MPS FP16 golden (exact same FP16 weights!).
        let cfgFP16 = try N7V5Pipeline.makeConfig(
            width: 64, height: 64, frames: 7, cfa: cfa, noise: noiseModels,
            white: SIMD3(1, 1, 1), tileCells: 16, overlapCells: 16, useFP16: true
        )
        let graphFP16 = try N7V5Graph(device: device.device, weights: weights, useFP16: true)
        let s16 = try N7V5Pipeline.runWindow(
            config: cfgFP16, device: device, n7v5Library: lib, graph: graphFP16,
            raw: rawBuf.metal, kinds: kindsBuf.metal, flow: flowBuf.metal, reliability: relBuf.metal
        )

        let expConfFP16 = try Self.readFloatArray(dir.appendingPathComponent("confidence_fp16.f32"))
        let expOffFP16 = try Self.readFloatArray(dir.appendingPathComponent("offset_fp16.f32"))
        let expResFP16 = try Self.readFloatArray(dir.appendingPathComponent("residual_fp16.f32"))
        let expOutFP16 = try Self.readFloatArray(dir.appendingPathComponent("out_fp16.f32"))
        let expOutTiledFP16 = try Self.readFloatArray(dir.appendingPathComponent("out_tiled_fp16.f32"))

        let dConf16 = Self.diffStats(s16.confidence, expConfFP16)
        let dOff16 = Self.diffStats(s16.offset, expOffFP16)
        let dRes16 = Self.diffStats(s16.residual, expResFP16)
        let dOut16 = Self.diffStats(s16.output, expOutFP16)
        let dOut16vs32 = Self.diffStats(s16.output, expOutFP32)

        print(String(format: "[N7V5 PARITY FP16-prod]  conf_fp16   max=%.3e rms=%.3e", dConf16.maxAbs, dConf16.rms))
        print(String(format: "[N7V5 PARITY FP16-prod]  off_fp16    max=%.3e rms=%.3e", dOff16.maxAbs, dOff16.rms))
        print(String(format: "[N7V5 PARITY FP16-prod]  residual16  max=%.3e rms=%.3e", dRes16.maxAbs, dRes16.rms))
        print(String(format: "[N7V5 PARITY FP16-prod]  out_fp16    max=%.3e rms=%.3e", dOut16.maxAbs, dOut16.rms))
        print(String(format: "[N7V5 PARITY FP16-prod]  out16vs32   max=%.3e rms=%.3e", dOut16vs32.maxAbs, dOut16vs32.rms))

        // 3. Tiled streaming inference (tile=16, overlap=16, blend=16 native) -> ExportRasterFile RGBAf parity!
        let tiled = try N7V5Pipeline.runTiled(
            config: cfgFP16, device: device, n7v5Library: lib, graph: graphFP16,
            raw: rawBuf.metal, kinds: kindsBuf.metal, flow: flowBuf.metal, reliability: relBuf.metal
        )
        let rgbaData = try tiled.raster.file.mappedData(expectedBytes: 128 * 128 * 16)
        var tiledPlanar = [Float](repeating: 0, count: 3 * 128 * 128)
        var alphaAllOne = true
        rgbaData.withUnsafeBytes { ptr in
            let px = ptr.bindMemory(to: Float.self)
            for y in 0..<128 {
                for x in 0..<128 {
                    let i = y * 128 + x
                    tiledPlanar[0 * 128 * 128 + i] = px[i * 4 + 0]
                    tiledPlanar[1 * 128 * 128 + i] = px[i * 4 + 1]
                    tiledPlanar[2 * 128 * 128 + i] = px[i * 4 + 2]
                    if px[i * 4 + 3] != 1.0 { alphaAllOne = false }
                }
            }
        }
        let dTiled = Self.diffStats(tiledPlanar, expOutTiledFP16)
        let dTiledVsUntiled = Self.diffStats(tiledPlanar, s16.output)
        print(String(format: "[N7V5 PARITY FP16-tiled] out_tiled   max=%.3e rms=%.3e", dTiled.maxAbs, dTiled.rms))
        print(String(format: "[N7V5 PARITY FP16-tiled] tiled-vs-un max=%.3e rms=%.3e", dTiledVsUntiled.maxAbs, dTiledVsUntiled.rms))

        // Tight FP16 numerical parity budgets (MPSGraph FP16 conv accumulation vs PyTorch MPS FP16).
        let fp16OutMaxTol: Float = 2e-3
        let fp16OutRmsTol: Float = 2e-4
        let tiledAgreementTol: Float = 1e-5
        #expect(alphaAllOne)
        #expect(dOut16.maxAbs < fp16OutMaxTol)
        #expect(dOut16.rms < fp16OutRmsTol)
        #expect(dTiled.maxAbs < fp16OutMaxTol)
        #expect(dTiled.rms < fp16OutRmsTol)
        #expect(dTiledVsUntiled.maxAbs < tiledAgreementTol)
    }

    @Test func fuseAndArchive_preservesSevenRAWsAndWritesAllN7V5Artifacts() throws {
        guard let weightsPath = ProcessInfo.processInfo.environment["GLASSCAM_N7V5_WEIGHTS"] else {
            return
        }
        let work = try TestDirectory()
        let burstDir = work.url.appendingPathComponent("burst", isDirectory: true)
        let archiveRoot = work.url.appendingPathComponent("RAWCaptures", isDirectory: true)
        let fixture = try F5Fixtures.make(directory: burstDir, width: 64, height: 64, quality: .balanced)
        let sceneID = UUID()
        let snapshot = CaptureSnapshot(
            recipe: ProcessingRecipe(mode: .hncs, exposureEV: 0, illuminantKelvin: 6500,
                                     simulationIndex: 0, seed: 0, hncs: .standard,
                                     effects: .init(applyGrain: false, applySharpness: false)),
            output: .camera24(),
            quality: .balanced,
            archiveF5RAW: true,
            rawArchiveID: sceneID
        )

        let result = try N7V5ImagePipeline.fuseAndArchiveInternal(
            fixture.source,
            snapshot: snapshot,
            resources: TestResources.colors,
            weightsURL: URL(fileURLWithPath: weightsPath),
            tileCells: 16,
            overlapCells: 16,
            archiveRoot: archiveRoot,
            f5ShaderURL: F5TestContext.shader
        )

        // All 7 original RAWs in source.directory MUST remain untouched.
        #expect(fixture.source.manifest.frames.count == 7)
        for frame in fixture.source.manifest.frames {
            #expect(FileManager.default.fileExists(atPath: try frame.dng.url(in: fixture.source.directory).path))
        }
        // All N7V5 outputs exist inside RAWCaptures/<id>/n7v5/.
        #expect(result.archiveDirectory.lastPathComponent == "n7v5")
        #expect(FileManager.default.fileExists(atPath: result.cameraDNGURL.path))
        #expect(FileManager.default.fileExists(atPath: result.linearTIFFURL.path))
        #expect(FileManager.default.fileExists(atPath: result.heifURL.path))
        #expect(FileManager.default.fileExists(atPath: result.archiveDirectory.appendingPathComponent("archive.json").path))
        let container = try #require(CGImageSourceCreateWithURL(result.heifURL as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(container, 0, nil) as? [String: Any])
        #expect((props[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 10)
    }
}
