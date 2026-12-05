import Testing
import Foundation
import ImagingCore
import GlassCamTestSupport
@testable import F5

@Suite(.serialized)
struct F5CurvatureRAWTests {
    @Test func declaredBadPixel_isRepairedFromSameCFANeighborsAndKeepsMask() throws {
        let work = try TestDirectory(), width = 8, height = 6
        var samples = [UInt16](repeating: 16000,count: width * height)
        let defect = 2 * width + 2
        samples[defect] = 12345
        var payload = Data()
        F5DecoderTests.be(UInt32(12345),&payload); F5DecoderTests.be(UInt32(0),&payload)
        let fixture = try F5Fixtures.make(directory: work.url,inputFrames: [samples],
            additionalDNGTags: [F5DecoderTests.opcode(4,0,payload,list: 51008)],quality: .speed)
        let device = try F5MetalDevice(maximumBytes: 8 * 1024 * 1024,shaderURL: F5TestContext.shader,isCancelled: { false })
        let frames = try fixture.canonical.map { try F5MetalFrame.upload($0,to: device) }

        let result = try F5CurvatureRAW(frames: frames,device: device)

        let values = result.values, kinds = result.kinds
        defer { withExtendedLifetime(values) {}; withExtendedLifetime(kinds) {} }
        let expected = Float((16000.0 - 512) / 65023)
        #expect(abs(values.metal.contents().assumingMemoryBound(to: Float.self)[defect] - expected) < 2e-6)
        #expect(kinds.metal.contents().assumingMemoryBound(to: UInt8.self)[defect] == 3)
        #expect(fixture.canonical[0].event(x: 2,y: 2).code == 12345)
    }

    @Test(arguments: [UInt16.min, UInt16.max])
    func companionBadPixelWithCensoredNeighbors_preservesReferenceRadiance(censoredCode: UInt16) throws {
        let directory = try TestDirectory(), side = 16, frames = 2
        let referenceCode: UInt16 = 16000, badCode: UInt16 = 12345
        let reference = [UInt16](repeating: referenceCode, count: side * side)
        var companion = [UInt16](repeating: censoredCode, count: reference.count)
        let center = side / 2
        companion[center * side + center] = badCode
        var payload = Data()
        F5DecoderTests.be(UInt32(badCode), &payload)
        F5DecoderTests.be(UInt32(0), &payload)
        let fixture = try F5Fixtures.make(directory: directory.url, width: side, height: side,
            inputFrames: [reference, companion] + Array(repeating: reference, count: 5),
            additionalDNGTags: [F5DecoderTests.opcode(4, 0, payload, list: 51008)], quality: .balanced)
        let device = try F5MetalDevice(maximumBytes: 8 * 1024 * 1024, shaderURL: F5TestContext.shader, isCancelled: { false })
        let uploaded = try fixture.canonical.prefix(frames).map { try F5MetalFrame.upload($0, to: device) }
        let decoded = try F5CurvatureRAW(frames: uploaded, device: device)
        let source = try F5CurvatureBayerSource(device: device, width: side, height: side, frames: frames, tileSize: side,
            cfa: [0, 1, 1, 2], noise: decoded.noise, raw: decoded.values, kinds: decoded.kinds,
            flow: device.upload([SIMD2<Float>](repeating: .zero, count: frames), label: "Identity registration"),
            reliability: device.upload([Float](repeating: 1, count: frames * side * side / 4), label: "Unit photometric reliability"))

        let result = try F5CurvatureRaster(device: device).reconstruct(source: source, scale: 2)

        let pixelCount = result.width * result.height
        let data = try result.file.mappedData(expectedBytes: pixelCount * MemoryLayout<SIMD4<Float>>.stride)
        let metadata = fixture.canonical[0].record.metadata
        let expected = Float((Double(referenceCode) - metadata.black(x: center, y: center)) / fixture.profile.whiteScale)
        let maximumError = data.withUnsafeBytes { raw in
            raw.bindMemory(to: SIMD4<Float>.self).reduce(Float(0)) { error, pixel in
                guard pixel.x.isFinite, pixel.y.isFinite, pixel.z.isFinite else { return .infinity }
                return max(error, abs(pixel.x - expected), abs(pixel.y - expected), abs(pixel.z - expected))
            }
        }
        let linearTolerance: Float = 3e-5 // Shared full-raster 14-bit half-step budget.
        #expect(maximumError < linearTolerance)
    }

    @Test(arguments: ["native", "mapped", "gain"], [CaptureQuality.f5, .balanced])
    func integerRAWDecode_matchesCanonicalEventsIncludingExposureAndGain(mapping: String, quality: CaptureQuality) throws {
        let context = try F5TestContext(mapping: mapping, quality: quality), fixture = context.fixture
        let device = try F5MetalDevice(maximumBytes: 8 * 1024 * 1024, shaderURL: F5TestContext.shader, isCancelled: { false })
        let uploaded = try fixture.canonical.map { try F5MetalFrame.upload($0, to: device) }

        let decoded = try F5CurvatureRAW(frames: uploaded, device: device)
        defer { withExtendedLifetime(decoded) {} }

        let values = decoded.values.metal.contents().assumingMemoryBound(to: Float.self)
        let kinds = decoded.kinds.metal.contents().assumingMemoryBound(to: UInt8.self)
        var maximum = 0.0, mismatches = 0
        for f in fixture.canonical.indices { for y in 0..<6 { for x in 0..<8 {
            let event = fixture.canonical[f].event(x: x, y: y)
            let expected = (event.lower + event.upper) / (2 * event.exposure * event.eta)
            maximum = max(maximum, abs(Double(values[(f * 6 + y) * 8 + x]) - expected))
            if kinds[(f * 6 + y) * 8 + x] != UInt8(event.kind.rawValue) { mismatches += 1 }
        }}}
        let linearTolerance = 2e-6 // One FP32 canonicalization, including short-frame scaling.
        #expect(maximum < linearTolerance)
        #expect(mismatches == 0)
    }

    @Test(arguments: [1, 4], [CaptureQuality.f5, .balanced])
    func censoredCodes_keepDeliveredCentersAndCensorKinds(divisor: Int, quality: CaptureQuality) throws {
        let directory = try TestDirectory(), width = 8, height = 6
        let maximum: UInt16 = divisor == 4 ? 16383 : 65535
        let codes = (0..<width * height).map { $0 % 2 == 0 ? UInt16(0) : maximum }
        let frameCount = try #require(quality.bayerFrameCount)
        let fixture = try F5Fixtures.make(directory: directory.url, width: width, height: height,
                                         inputFrames: Array(repeating: codes, count: frameCount), codeDivisor: divisor, quality: quality)
        let device = try F5MetalDevice(maximumBytes: 8 * 1024 * 1024, shaderURL: F5TestContext.shader, isCancelled: { false })
        let uploaded = try fixture.canonical.map { try F5MetalFrame.upload($0, to: device) }

        let decoded = try F5CurvatureRAW(frames: uploaded, device: device)
        defer { withExtendedLifetime(decoded) {} }

        let values = decoded.values.metal.contents().assumingMemoryBound(to: Float.self)
        let kinds = decoded.kinds.metal.contents().assumingMemoryBound(to: UInt8.self)
        var maximumError = 0.0, mismatches = 0
        for f in fixture.canonical.indices { for i in 0..<width * height {
            let x = i % width, y = i / width, frame = fixture.canonical[f]
            let expected = (Double(codes[i]) / Double(divisor) - frame.record.metadata.black(x: x, y: y)) / fixture.profile.whiteScale / frame.exposure
            maximumError = max(maximumError, abs(Double(values[f * width * height + i]) - expected))
            let expectedKind: UInt8 = i % 2 == 0 ? 2 : 1
            if kinds[f * width * height + i] != expectedKind { mismatches += 1 }
        }}
        let linearTolerance = 2e-6 // Delivered centers retain signed shadows and HDR short-frame radiance.
        #expect(maximumError < linearTolerance)
        #expect(mismatches == 0)
    }

    @Test func borrowedValues_retainNativeAllocationUntilReleased() throws {
        let context = try F5TestContext(), device = try F5MetalDevice(maximumBytes: 8 * 1024 * 1024, shaderURL: F5TestContext.shader, isCancelled: { false })
        let frames = try context.fixture.canonical.map { try F5MetalFrame.upload($0, to: device) }
        let original = withExtendedLifetime(frames) { device.allocatedBytes }
        var decoded: F5CurvatureRAW? = try F5CurvatureRAW(frames: frames, device: device)
        var pixels: F5MetalBuffer? = decoded?.values
        decoded = nil
        let retained = withExtendedLifetime(pixels) { device.allocatedBytes }

        pixels = nil

        #expect(retained > original)
        #expect(device.allocatedBytes == original)
        withExtendedLifetime(frames) {}
    }
}
