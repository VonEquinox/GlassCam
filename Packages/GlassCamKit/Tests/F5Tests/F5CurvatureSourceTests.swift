import Testing
import Foundation
import CMetalF5
import GlassCamTestSupport
@testable import F5

@Suite(.serialized)
struct F5CurvatureSourceTests {
    @Test func singleFrame_curvatureReducesNoiseAndPreservesLowFrequencyTexture() throws {
        let device = try device(), width = 80, height = 80
        let pattern: [UInt32] = [0,1,1,2]
        var state: UInt64 = 0x69736f
        var samples: [Float] = [], signal: [SIMD3<Float>] = []
        for y in 0..<height { for x in 0..<width {
            let light = Float(0.04 * sin(Double(x) * 0.09 + Double(y) * 0.05))
            let target = SIMD3<Float>(0.2,0.3,0.4) + SIMD3<Float>(repeating: light)
            signal.append(target)
            state = state &* 6364136223846793005 &+ 1
            let noise = (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.04
            samples.append(target[Int(pattern[(y & 1) * 2 + (x & 1)])] + noise)
        } }
        let tiles = ((width + 15) / 16) * ((height + 15) / 16)
        let prepared = try F5CurvatureBayerSource(device: device,width: width,height: height,frames: 1,tileSize: 16,
            cfa: pattern, noise: [F5Fixtures.noiseModel(beta: 0.04 * 0.04 / 12)],
            raw: device.upload(samples,label: "Noisy known Bayer signal"),
            kinds: device.upload([UInt8](repeating: 0, count: samples.count), label: "Normal RAW sample kinds"),
            flow: device.upload([SIMD2<Float>](repeating: .zero,count: tiles),label: "Single-frame identity"),
            reliability: device.upload([Float](repeating: 1,count: width * height / 4),label: "Single-frame confidence"))

        let result = try F5CurvatureRaster(device: device).reconstruct(source: prepared,scale: 1)

        let output = try result.file.mappedData(expectedBytes: width * height * 16)
        let rms = output.withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: SIMD4<Float>.self)
            var squared: Double = 0
            for i in signal.indices {
                let error = SIMD3(values[i].x,values[i].y,values[i].z) - signal[i]
                squared += Double(error.x * error.x + error.y * error.y + error.z * error.z)
            }
            return sqrt(squared / Double(width * height * 3))
        }
        let inputNoiseRMS = 0.04 / sqrt(12.0)
        #expect(rms < inputNoiseRMS * 0.7)
    }
    private let patterns: [[UInt32]] = [[0,1,1,2], [2,1,1,0], [1,0,2,1], [1,2,0,1]]
    private func device() throws -> F5MetalDevice {
        try F5MetalDevice(maximumBytes: 32 * 1024 * 1024, shaderURL: F5TestContext.shader, isCancelled: { false })
    }
    private let shifts: [SIMD2<Float>] = [.zero, .init(0.25,0.5), .init(-0.5,0.25), .init(0.75,-0.5),
                                         .init(-0.75,0.25), .init(0.5,0.75), .init(-0.25,-0.5)]
    private func source(device: F5MetalDevice, pattern: [UInt32], wave: Bool,
                        invalidReliability: Float? = nil, cameraConstant: Bool = false,
                        width: Int = 80, height: Int = 80) throws -> F5CurvatureBayerSource {
        let frames = shifts.count, tiles = ((width + 15) / 16) * ((height + 15) / 16)
        let base = SIMD3<Float>(0.2,0.3,0.4), slope = SIMD2<Float>(0.0002,0.0003)
        let raw = (0..<frames * width * height).map { i -> Float in
            let f = i / (width * height), x = i % width, y = i / width % height
            if cameraConstant { return base[Int(pattern[(y & 1) * 2 + (x & 1)])] }
            if !wave { return 1.2 }
            return base[Int(pattern[(y & 1) * 2 + (x & 1)])] + slope.x * (Float(x) - shifts[f].x) + slope.y * (Float(y) - shifts[f].y)
        }
        let flow = (0..<frames * tiles).map { shifts[$0 / tiles] }
        var reliability = [Float](repeating: 1, count: frames * width * height / 4)
        if let invalidReliability { reliability[0] = invalidReliability }
        return try .init(device: device, width: width, height: height, frames: frames, tileSize: 16,
                         cfa: pattern, noise: .init(repeating: F5Fixtures.noiseModel(), count: frames),
                         raw: device.upload(raw, label: "Analytic Bayer ramp"),
                         kinds: device.upload([UInt8](repeating: 0, count: raw.count), label: "Normal RAW sample kinds"),
                         flow: device.upload(flow, label: "Known subpixel motion"),
                         reliability: device.upload(reliability, label: "Known reliability"))
    }

    @Test(arguments: [[UInt32(0),1,1,2], [UInt32(2),1,1,0], [UInt32(1),0,2,1], [UInt32(1),2,0,1]])
    func translatedBayerRamp_preparesCameraStatisticsAndUnwindowedSamples(pattern: [UInt32]) throws {
        let device = try device(), source = try source(device: device, pattern: pattern, wave: true)
        let native = try F5CurvatureNative(device: device, width: 0, height: 0, scale: 1, capacity: 1, planes: 28, slots: 1, estimateColorPrior: true)
        defer { withExtendedLifetime(native) {} }
        var input = gc_f5_curvature_input(native.handle, 0), origin = gc_f5_curve_origin(x: 16, y: 16)

        try source.prepare(origins: &origin, count: 1, input: &input)

        let expectedMean = SIMD3<Float>(0.2,0.3,0.4) + SIMD3<Float>(repeating: (0.0002 + 0.0003) * 31.5)
        var meanError: Float = 0, varianceError: Float = 0, observationError: Float = 0
        for c in 0..<3 {
            meanError = max(meanError, abs(input.means[c] - expectedMean[c]))
            // Variance of a uniformly sampled 32-pixel linear ramp: (32²−1)/12.
            let expectedVariance: Float = (0.0002 * 0.0002 + 0.0003 * 0.0003) * 85.25
            varianceError = max(varianceError, abs(input.statistics[c] - expectedVariance))
        }
        for row in 0..<28 {
            let phase = row % 4, shift = shifts[row / 4], channel = Int(pattern[phase])
            let base = SIMD3<Float>(0.2,0.3,0.4)[channel]
            let position = SIMD2(input.models[row * 4], input.models[row * 4 + 1])
            for i in 0..<256 {
                let x = Float(16 + i % 16 * 2) + position.x, y = Float(16 + i / 16 * 2) + position.y
                observationError = max(observationError, abs(input.samples[row * 256 + i] - (base + 0.0002 * x + 0.0003 * y)))
            }
            let expectedX = floor(shift.x / 2) * 2 - shift.x + Float(phase % 2)
            observationError = max(observationError, abs(position.x - expectedX), abs(input.models[row * 4 + 3] - 1))
        }
        // Absolute FP32 reduction/interpolation budgets are below a normalized
        // 14-bit code step; variance uses its squared-light scale.
        #expect(meanError < 2e-6)
        #expect(varianceError < 1e-9)
        #expect(observationError < 2e-6)
    }

    @Test(arguments: [0.5, 1.0, 2.0])
    func differingExposure_propagatesPhaseAndInterpolatedGuideNoise(ratio: Double) throws {
        let device = try device(), directory = try TestDirectory()
        let width = 64, height = 64, tilesPerFrame = 16
        let pattern: [UInt32] = [0, 1, 1, 2]
        let black = 2112, signal = 4000, nativeWhite = 16380
        let exposure = 0.008
        let ratios = [1, ratio] + Array(repeating: 1.0, count: 5)
        let codes = ratios.map { [UInt16](repeating: UInt16(black + Int(Double(signal) * $0)), count: width * height) }
        let shot = [1e-8, 2e-8, 4e-8], readVariance = [2e-10, 3e-10, 8e-10]
        let noiseTag = F5Fixtures.doubles(51041, [shot[0], readVariance[0], shot[1], readVariance[1], shot[2], readVariance[2]])
        let fixture = try F5Fixtures.make(directory: directory.url, width: width, height: height, inputFrames: codes, codeDivisor: 4,
            deliveredExposures: ratios.map { exposure * $0 }, additionalDNGTags: [noiseTag], quality: .balanced)
        let uploaded = try fixture.canonical.prefix(2).map { frame in
            let profile = try F5BayerModel.make(frame.record, hardware: fixture.profile.hardwareModel, os: fixture.profile.osBuild)
            let canonical = try F5CanonicalFrame(record: frame.record, codes: frame.codes, profile: profile, mainExposure: exposure)
            return try F5MetalFrame.upload(canonical, to: device)
        }
        let decoded = try F5CurvatureRAW(frames: uploaded, device: device)
        let shifts = Array(repeating: SIMD2<Float>.zero, count: tilesPerFrame) + Array(repeating: SIMD2<Float>(1, 0), count: tilesPerFrame)
        let source = try F5CurvatureBayerSource(device: device, width: width, height: height, frames: 2, tileSize: 16,
            cfa: pattern, noise: decoded.noise, raw: decoded.values, kinds: decoded.kinds,
            flow: device.upload(shifts, label: "Half a CFA spacing horizontally"),
            reliability: device.upload([Float](repeating: 1, count: 2 * width * height / 4), label: "Unit photometric reliability"))
        let native = try F5CurvatureNative(device: device, width: 0, height: 0, scale: 2, capacity: 1, planes: 8, slots: 1, estimateColorPrior: true)
        defer { withExtendedLifetime(native) {} }
        var input = gc_f5_curvature_input(native.handle, 0), origin = gc_f5_curve_origin(x: 16, y: 16)

        try source.prepare(origins: &origin, count: 1, input: &input)

        let nativeSpan = Double(nativeWhite - black)
        let radiance = Double(signal) / nativeSpan
        let adcVariance = 1 / (12 * nativeSpan * nativeSpan)
        let expected = ratios.prefix(2).flatMap { exposure in
            pattern.map { phase in shot[Int(phase)] * radiance / exposure + (readVariance[Int(phase)] + adcVariance) / (exposure * exposure) }
        }
        let maxVarianceError = expected.indices.map { abs(Double(input.models[$0 * 4 + 2]) - expected[$0]) }.max() ?? .infinity
        let maxRadianceError = (0..<3).map { abs(Double(input.means[$0]) - radiance) }.max() ?? .infinity
        // Phase-averaged energy of the red MHC stencil, directly and after a half-CFA shift.
        let stationary = zip([288.0, 63, 63, 90], expected.prefix(4)).reduce(0.0) { $0 + $1.0 * $1.1 } / 512
        let shifted = zip([336.0, 47, 77, 54], expected.suffix(4)).reduce(0.0) { $0 + $1.0 * $1.1 } / 1024
        let expectedRedGuideVariance = (stationary + shifted) / 4
        let varianceTolerance = 2e-13 // FP32 decode and summation, below the scaled ADC variance.
        #expect(maxRadianceError < 2e-6) // FP32 normalization of exactly representable input codes.
        #expect(maxVarianceError < varianceTolerance)
        #expect(abs(Double(input.statistics[4]) - expectedRedGuideVariance) < varianceTolerance)
    }

    enum CensorCase: CaseIterable, Sendable {
        case companionUpper, companionLower, allUpper, allLower, referenceUpper

        var radiance: SIMD3<Float> {
            switch self {
            case .companionUpper: .init(0.75, 0.85, 0.90)
            case .companionLower: .init(0.015, 0.025, 0.035)
            case .allUpper: .init(repeating: 1)
            case .allLower: .init(repeating: -0.03)
            case .referenceUpper: .init(1.25, 1.35, 1.40)
            }
        }

        func event(frame: Int, phase: Int, x: Int, channel: Int) -> (Float, UInt8) {
            let expected = radiance[channel]
            switch self {
            case .companionUpper where frame == 1 && phase == 1 && x < 16: return (0.5, 1)
            case .companionLower where frame == 1 && phase == 1 && x < 16: return (-0.12, 2)
            case .allUpper: return (frame == 0 ? expected : 0.5, 1)
            case .allLower: return (frame == 0 ? expected : -0.12, 2)
            case .referenceUpper where frame == 0: return (1, 1)
            default: return (expected, 0)
            }
        }
    }

    private func censoredSource(_ scenario: CensorCase, device: F5MetalDevice) throws -> F5CurvatureBayerSource {
        let width = 32, height = 32, pattern: [UInt32] = [1, 2, 0, 1]
        let events = (0..<(2 * width * height)).map { index in
            let x = index % width, y = index / width % height, phase = (y & 1) * 2 + (x & 1)
            return scenario.event(frame: index / (width * height), phase: phase, x: x, channel: Int(pattern[phase]))
        }
        let shifts = Array(repeating: SIMD2<Float>.zero, count: 4) + Array(repeating: SIMD2<Float>(0.5, -0.25), count: 4)
        return try .init(device: device, width: width, height: height, frames: 2, tileSize: 16,
            cfa: pattern, noise: .init(repeating: F5Fixtures.noiseModel(), count: 2),
            raw: device.upload(events.map(\.0), label: "Bayer radiance and censored centers"),
            kinds: device.upload(events.map(\.1), label: "Sensor censor kinds"),
            flow: device.upload(shifts, label: "Fractional alignment"),
            reliability: device.upload([Float](repeating: 1, count: 2 * width * height / 4), label: "Unit photometric reliability"))
    }

    @Test(arguments: [CensorCase.companionUpper, .companionLower])
    func companionCensor_preservesGuideAndDisablesOnlyAffectedPlane(scenario: CensorCase) throws {
        let device = try device(), source = try censoredSource(scenario, device: device)
        let native = try F5CurvatureNative(device: device, width: 0, height: 0, scale: 2, capacity: 1, planes: 8, slots: 1, estimateColorPrior: true)
        defer { withExtendedLifetime(native) {} }
        var input = gc_f5_curvature_input(native.handle, 0), origin = gc_f5_curve_origin(x: 0, y: 0)

        try source.prepare(origins: &origin, count: 1, input: &input)

        let difference = SIMD3(input.means[0], input.means[1], input.means[2]) - scenario.radiance
        let confidences = (4..<8).map { input.models[$0 * 4 + 3] }
        #expect(max(abs(difference.x), abs(difference.y), abs(difference.z)) < 2e-6) // FP32 MHC and patch reduction.
        #expect(confidences == [1, 0, 1, 1])
    }

    @Test(arguments: CensorCase.allCases)
    func censoredBurst_preservesAvailableRadianceAndReferenceFallback(scenario: CensorCase) throws {
        let device = try device(), source = try censoredSource(scenario, device: device)

        let result = try F5CurvatureRaster(device: device).reconstruct(source: source, scale: 2, batchSize: 2)

        let data = try result.file.mappedData(expectedBytes: result.width * result.height * 16)
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let expected = SIMD4(scenario.radiance.x, scenario.radiance.y, scenario.radiance.z, 1)
        let maximum = values.enumerated().reduce(Float(0)) { max($0, abs($1.element - expected[$1.offset % 4])) }
        let allFinite = values.allSatisfy(\.isFinite)
        #expect(allFinite)
        #expect(maximum < 3e-5) // 14-bit half-step for the complete 2× raster, including reflected sensor edges.
    }

    @Test(arguments: [1, 2])
    func normalizedBayerToRaster_preservesHDRThroughGuideAndCurvature(scale: Int) throws {
        let device = try device(), source = try source(device: device, pattern: patterns[0], wave: false, width: 70, height: 78)

        let result = try F5CurvatureRaster(device: device).reconstruct(source: source, scale: scale, batchSize: 3)

        let data = try result.file.mappedData(expectedBytes: result.width * result.height * 16)
        let maximum = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: SIMD4<Float>.self).reduce(Float(0)) { maximum, pixel in
                max(maximum, abs(pixel.x - 1.2), abs(pixel.y - 1.2), abs(pixel.z - 1.2), abs(pixel.w - 1))
            }
        }
        let linearTolerance: Float = 3e-5 // Shared full-raster linear-light budget.
        #expect(maximum < linearTolerance)
    }

    @Test(arguments: [[UInt32(0),1,1,2], [UInt32(2),1,1,0]])
    func reflectedSourceBoundary_preservesCFAPlaneColors(pattern: [UInt32]) throws {
        let device = try device(), source = try source(device: device, pattern: pattern, wave: false, cameraConstant: true)
        let native = try F5CurvatureNative(device: device, width: 0, height: 0, scale: 1, capacity: 1, planes: 28, slots: 1, estimateColorPrior: true)
        defer { withExtendedLifetime(native) {} }
        var input = gc_f5_curvature_input(native.handle, 0), origin = gc_f5_curve_origin(x: -16, y: -16)

        try source.prepare(origins: &origin, count: 1, input: &input)

        let base = SIMD3<Float>(0.2,0.3,0.4)
        let samples = UnsafeBufferPointer(start: input.samples, count: 28 * 256)
        let maximum = samples.enumerated().reduce(Float(0)) { maximum, entry in
            max(maximum, abs(entry.element - base[Int(pattern[entry.offset / 256 % 4])]))
        }
        #expect(maximum == 0)
    }

    @Test(arguments: [[UInt32(0),1,1,2], [UInt32(2),1,1,0], [UInt32(1),0,2,1], [UInt32(1),2,0,1]],
          [SIMD2<Int32>(-16,-16), .init(64,-16), .init(-16,64), .init(64,64), .init(16,16)])
    func sensorEdgeGuide_preservesConstantCameraColour(pattern: [UInt32], position: SIMD2<Int32>) throws {
        let device = try device()
        let source = try source(device: device, pattern: pattern, wave: false, cameraConstant: true)
        let native = try F5CurvatureNative(device: device, width: 0, height: 0, scale: 1, capacity: 1, planes: 28, slots: 1, estimateColorPrior: true)
        defer { withExtendedLifetime(native) {} }
        var input = gc_f5_curvature_input(native.handle, 0)
        var origin = gc_f5_curve_origin(x: position.x, y: position.y)

        try source.prepare(origins: &origin, count: 1, input: &input)

        let mean = SIMD3(input.means[0], input.means[1], input.means[2])
        let difference = mean - SIMD3<Float>(0.2, 0.3, 0.4)
        // The same FP32 reduction budget as an interior 32×32 guide patch.
        #expect(max(abs(difference.x), abs(difference.y), abs(difference.z)) < 2e-6)
        #expect(max(input.statistics[0], input.statistics[1], input.statistics[2]) < 1e-9)
    }

    @Test(arguments: [Float.nan, Float(-0.1), Float(1.1)])
    func invalidReliability_rejectsGPUPreparation(value: Float) throws {
        let device = try device(), source = try source(device: device, pattern: patterns[0], wave: false, invalidReliability: value)

        #expect(throws: F5Failure.self) { try F5CurvatureRaster(device: device).reconstruct(source: source) }
    }

    @Test func sourceLifetime_keepsBorrowedGPUInputsAccounted() throws {
        let device = try device()
        var retained: F5CurvatureBayerSource? = try source(device: device, pattern: patterns[0], wave: false)
        let activeBytes = withExtendedLifetime(retained) { device.allocatedBytes }

        retained = nil

        #expect(activeBytes >= 7 * 80 * 80 * 4)
        #expect(device.allocatedBytes == 0)
        withExtendedLifetime(retained) {}
    }
}
