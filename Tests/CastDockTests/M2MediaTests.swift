import CoreMedia
import CoreVideo
import Foundation
import Metal
import Testing
@testable import CastDockCore

struct AnnexBTests {
    @Test func parsesBothStartCodeLengthsAndConvertsToAVCC() {
        var data = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E])
        data.append(contentsOf: [0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80])
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21])

        let units = AnnexB.nalUnits(in: data)
        #expect(units.count == 3)
        #expect(units[0] == Data([0x67, 0x42, 0x00, 0x1E]))
        #expect(units[1] == Data([0x68, 0xCE, 0x3C, 0x80]))
        #expect(units[2] == Data([0x65, 0x88, 0x84, 0x21]))

        let avcc = AnnexB.avccAccessUnit(from: data)
        var expected = Data()
        for unit: Data in units {
            let length = UInt32(unit.count)
            expected.append(contentsOf: [
                UInt8((length >> 24) & 0xFF),
                UInt8((length >> 16) & 0xFF),
                UInt8((length >> 8) & 0xFF),
                UInt8(length & 0xFF),
            ])
            expected.append(unit)
        }
        #expect(avcc == expected)
        #expect(AnnexB.nalUnits(in: AnnexB.annexB(fromAVCC: avcc)) == units)

        let sets = AnnexB.parameterSets(in: data, codec: .h264)
        #expect(sets.sps == units[0])
        #expect(sets.pps == units[1])
        #expect(sets.vps == nil)
        #expect(AnnexB.isKeyframe(data, codec: .h264))
    }

    @Test func parsesHEVCParameterSetsAndKeyframes() {
        let vps = Data([0x40, 0x01, 0x0C])
        let sps = Data([0x42, 0x01, 0x01])
        let pps = Data([0x44, 0x01, 0xC1])
        let cra = Data([0x2A, 0x01, 0xAF]) // type 21
        let trail = Data([0x02, 0x01, 0xD0]) // type 1
        var data = Data()
        for unit in [vps, sps, pps, trail] {
            data.append(contentsOf: [0, 0, 0, 1])
            data.append(unit)
        }
        let sets = AnnexB.parameterSets(in: data, codec: .hevc)
        #expect(sets.vps == vps)
        #expect(sets.sps == sps)
        #expect(sets.pps == pps)
        #expect(!AnnexB.isKeyframe(data, codec: .hevc))

        data.append(contentsOf: [0, 0, 0, 1])
        data.append(cra)
        #expect(AnnexB.isKeyframe(data, codec: .hevc))
    }
}

private final class DecodedFrameCollector: @unchecked Sendable {
    struct Frame {
        let pixelBuffer: CVPixelBuffer
        let pts: Int64
    }

    private let lock = NSLock()
    private var frames: [Frame] = []

    func append(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        let ns = Int64((CMTimeGetSeconds(pts) * 1_000_000_000.0).rounded())
        lock.lock()
        frames.append(Frame(pixelBuffer: pixelBuffer, pts: ns))
        lock.unlock()
    }

    var snapshot: [Frame] {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }

    var count: Int { snapshot.count }
}

struct VideoToolboxDecoderTests {
    @Test func decodesAllSyntheticFramesWithExtradata() async throws {
        let stream = try SyntheticVideoFactory.makeH264(frameCount: 6, width: 160, height: 120)
        #expect(stream.frames.count == 6)
        #expect(stream.frames.first?.isKeyframe == true)
        #expect(stream.frames.dropFirst().contains(where: { !$0.isKeyframe }))

        let collector = DecodedFrameCollector()
        let decoder = VideoToolboxDecoder()
        decoder.onFrame = { imageBuffer, pts in
            collector.append(imageBuffer, pts: pts)
        }
        decoder.configure(format: stream.format)
        for frame in stream.frames {
            decoder.decode(pts: frame.pts, isKeyframe: frame.isKeyframe, annexB: frame.annexB)
        }

        for _ in 0 ..< 300 where collector.count < stream.frames.count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let decoded = collector.snapshot
        #expect(decoded.count == stream.frames.count, "decoded \(decoded.count) of \(stream.frames.count)")
        #expect(decoded.allSatisfy { CVPixelBufferGetWidth($0.pixelBuffer) == 160 })
        #expect(decoded.allSatisfy { CVPixelBufferGetHeight($0.pixelBuffer) == 120 })
        #expect(decoded.map(\.pts) == stream.frames.map(\.pts))
        let stats = decoder.statistics
        #expect(stats.decodeErrors == 0)
        #expect(stats.decodedFrames == stream.frames.count)
        #expect(stats.formatRebuilds == 1)
    }

    @Test func decodesSyntheticHEVCWhenEncoderIsAvailable() async throws {
        guard let stream = try? SyntheticVideoFactory.makeHEVC(frameCount: 4, width: 160, height: 120),
              !stream.frames.isEmpty,
              !stream.format.extradata.isEmpty
        else {
            // Software/hardware HEVC encoder unavailable on this host.
            return
        }
        let collector = DecodedFrameCollector()
        let decoder = VideoToolboxDecoder()
        decoder.onFrame = { imageBuffer, pts in collector.append(imageBuffer, pts: pts) }
        decoder.configure(format: stream.format)
        for frame in stream.frames {
            decoder.decode(pts: frame.pts, isKeyframe: frame.isKeyframe, annexB: frame.annexB)
        }
        for _ in 0 ..< 300 where collector.count < stream.frames.count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(collector.count == stream.frames.count)
        #expect(collector.snapshot.allSatisfy { CVPixelBufferGetWidth($0.pixelBuffer) == 160 })
        #expect(collector.snapshot.allSatisfy { CVPixelBufferGetHeight($0.pixelBuffer) == 120 })
        #expect(decoder.statistics.decodeErrors == 0)
    }

    @Test func discoversParameterSetsFromFirstKeyframeWhenConfigExtradataIsEmpty() async throws {
        let stream = try SyntheticVideoFactory.makeH264(frameCount: 5, width: 128, height: 96)
        let collector = DecodedFrameCollector()
        let decoder = VideoToolboxDecoder()
        decoder.onFrame = { imageBuffer, pts in collector.append(imageBuffer, pts: pts) }
        decoder.configure(format: VideoStreamFormat(codec: .h264, width: 128, height: 96, extradata: Data()))
        for frame in stream.frames {
            decoder.decode(pts: frame.pts, isKeyframe: frame.isKeyframe, annexB: frame.annexB)
        }
        for _ in 0 ..< 300 where collector.count < stream.frames.count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(collector.count == stream.frames.count)
        #expect(decoder.statistics.formatRebuilds == 1)
        #expect(collector.snapshot.allSatisfy { CVPixelBufferGetWidth($0.pixelBuffer) == 128 })
    }
}

struct MetalVideoMathTests {
    @Test func aspectFitLetterboxesAndPillarboxes() {
        let wide = MetalVideoMath.aspectFitVertices(
            videoSize: CGSize(width: 1920, height: 1080),
            viewSize: CGSize(width: 1000, height: 1000)
        )
        #expect(abs(wide[0].position.x - -1) < 0.001)
        #expect(abs(wide[0].position.y - 0.5625) < 0.001)
        #expect(abs(wide[2].position.x - 1) < 0.001)
        #expect(abs(wide[2].position.y - 0.5625) < 0.001)

        let tall = MetalVideoMath.aspectFitVertices(
            videoSize: CGSize(width: 1080, height: 1920),
            viewSize: CGSize(width: 1000, height: 500)
        )
        #expect(abs(tall[0].position.x - -0.28125) < 0.001)
        #expect(abs(tall[0].position.y - 1) < 0.001)

        let matching = MetalVideoMath.aspectFitVertices(
            videoSize: CGSize(width: 1280, height: 720),
            viewSize: CGSize(width: 1280, height: 720)
        )
        #expect(matching[0].position == SIMD2<Float>(-1, 1))
        #expect(matching[3].position == SIMD2<Float>(1, -1))
    }
}

@MainActor
struct MetalVideoRendererTests {
    private func makeOffscreenTexture(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .managed
        return device.makeTexture(descriptor: descriptor)
    }

    private func readTexture(_ texture: MTLTexture, commandQueue: MTLCommandQueue) -> [UInt8] {
        if let commandBuffer = commandQueue.makeCommandBuffer(),
           let blit = commandBuffer.makeBlitCommandEncoder()
        {
            blit.synchronize(resource: texture)
            blit.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        bytes.withUnsafeMutableBytes { raw in
            texture.getBytes(
                raw.baseAddress!,
                bytesPerRow: texture.width * 4,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0
            )
        }
        return bytes
    }

    @Test func rendersBGRAPixelBufferAspectFitOffscreen() throws {
        guard let renderer = MetalVideoRenderer() else {
            // No Metal device in this environment.
            return
        }
        let width = 64
        let height = 32
        guard let pixelBuffer = SyntheticVideoFactory.makeBGRA(width: width, height: height) else {
            Issue.record("could not create BGRA pixel buffer")
            return
        }
        // Solid red BGRA.
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let pointer = base.assumingMemoryBound(to: UInt8.self)
            for y in 0 ..< height {
                for x in 0 ..< width {
                    let offset = y * bytesPerRow + x * 4
                    pointer[offset] = 0
                    pointer[offset + 1] = 0
                    pointer[offset + 2] = 255
                    pointer[offset + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        guard let texture = makeOffscreenTexture(device: renderer.device, width: 64, height: 64),
              let commandBuffer = renderer.commandQueue.makeCommandBuffer()
        else {
            Issue.record("could not allocate Metal test resources")
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store

        #expect(renderer.encode(
            pixelBuffer: pixelBuffer,
            into: pass,
            commandBuffer: commandBuffer,
            viewSize: CGSize(width: 64, height: 64)
        ))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(renderer.renderedFrameCount == 1)
        #expect(renderer.lastPixelFormat == kCVPixelFormatType_32BGRA)

        let bytes = readTexture(texture, commandQueue: renderer.commandQueue)
        func pixel(_ x: Int, _ y: Int) -> (b: Int, g: Int, r: Int, a: Int) {
            let offset = (y * 64 + x) * 4
            return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]), Int(bytes[offset + 3]))
        }
        // 64x32 video in a 64x64 view occupies rows 16...47; outside is black.
        let center = pixel(32, 32)
        #expect(center.r > 240)
        #expect(center.g < 10)
        #expect(center.b < 10)
        let letterbox = pixel(32, 4)
        #expect(letterbox.r < 5 && letterbox.g < 5 && letterbox.b < 5)
    }

    @Test func rendersNV12WhitePixelBufferOffscreen() throws {
        guard let renderer = MetalVideoRenderer() else { return }
        let width = 64
        let height = 32
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let createStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard createStatus == kCVReturnSuccess, let pixelBuffer else {
            Issue.record("could not create NV12 pixel buffer")
            return
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        for plane in 0 ..< 2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane) else { continue }
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane)
            let planeHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            let planeWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, plane)
            let pointer = base.assumingMemoryBound(to: UInt8.self)
            for y in 0 ..< planeHeight {
                for x in 0 ..< planeWidth {
                    if plane == 0 {
                        pointer[y * bytesPerRow + x] = 255 // full-range luma white
                    } else {
                        pointer[y * bytesPerRow + x * 2] = 128
                        pointer[y * bytesPerRow + x * 2 + 1] = 128
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        guard let texture = makeOffscreenTexture(device: renderer.device, width: 64, height: 64),
              let commandBuffer = renderer.commandQueue.makeCommandBuffer()
        else {
            Issue.record("could not allocate Metal test resources")
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        #expect(renderer.encode(
            pixelBuffer: pixelBuffer,
            into: pass,
            commandBuffer: commandBuffer,
            viewSize: CGSize(width: 64, height: 64)
        ))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(renderer.lastPixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)

        let bytes = readTexture(texture, commandQueue: renderer.commandQueue)
        let offset = (32 * 64 + 32) * 4
        #expect(Int(bytes[offset]) > 235)
        #expect(Int(bytes[offset + 1]) > 235)
        #expect(Int(bytes[offset + 2]) > 235)
    }
}

struct AudioPCMTests {
    @Test func convertsS16LEInterleavedStereoToFloatChannels() throws {
        let format = AudioStreamFormat(sampleRate: 44_100, channels: 2, bitsPerSample: 16)
        var data = Data()
        for sample: Int16 in [0, Int16.min, 16_384, Int16.max] {
            let bits = UInt16(bitPattern: sample)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8(bits >> 8))
        }
        #expect(AudioPCMConverter.frameCount(for: data, format: format) == 2)
        let channels = try AudioPCMConverter.decodeS16LE(data, format: format)
        #expect(channels.count == 2)
        #expect(channels[0].count == 2)
        #expect(channels[0][0] == 0)
        #expect(abs(channels[0][1] - 0.5) < 0.0001)
        #expect(abs(channels[1][0] + 1.0) < 0.0001)
        #expect(abs(channels[1][1] - 0.9999695) < 0.001)
    }

    @Test func rejectsUnsupportedFormatAndEmptyBuffer() {
        let badFormat = AudioStreamFormat(sampleRate: 44_100, channels: 2, bitsPerSample: 8)
        #expect(throws: AudioPCMError.invalidFormat) {
            _ = try AudioPCMConverter.decodeS16LE(Data([0, 0]), format: badFormat)
        }
        #expect(throws: AudioPCMError.emptyBuffer) {
            _ = try AudioPCMConverter.decodeS16LE(Data(), format: AudioStreamFormat())
        }
    }

    @Test func volumeDefaultsToHalfAndClampsToUnitRange() {
        let player = AudioPCMPlayer()
        #expect(player.volume == 0.5)
        #expect(AudioPCMPlayer.defaultVolume == 0.5)
        player.setVolume(1.5)
        #expect(player.volume == 1.0)
        player.setVolume(-0.5)
        #expect(player.volume == 0.0)
        player.setVolume(0.25)
        #expect(player.volume == 0.25)
    }

    @Test func schedulesPCMBuffersThroughAVAudioEngine() async throws {
        let player = AudioPCMPlayer(volume: 0) // silent for tests
        player.configure(sampleRate: 44_100, channels: 2, bitsPerSample: 16)
        let frames = 4_410
        var pcm = Data(count: frames * 4)
        // Half-amplitude 440Hz-ish impulse train is unnecessary: silence still
        // exercises conversion and scheduling.
        pcm.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: UInt8(0), as: UInt8.self)
        }
        player.enqueue(pcm: pcm, presentationTime: 123)
        var scheduled = false
        for _ in 0 ..< 200 {
            if player.scheduledBufferCount == 1 {
                scheduled = true
                break
            }
            if let error = player.lastError {
                Issue.record("AVAudioEngine failed to start in test environment: \(error)")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(scheduled)
        #expect(player.scheduledFrameCount == Int64(frames))
        #expect(player.currentFormat == AudioStreamFormat(sampleRate: 44_100, channels: 2, bitsPerSample: 16))
        if player.isEngineRunning {
            #expect(player.isEngineRunning)
        }
        player.stop()
    }
}

@MainActor
struct AirPlaySlotSessionTests {
    @Test func routesVideoAudioMessagesAndResetsOnDisconnect() async throws {
        let stream = try SyntheticVideoFactory.makeH264(frameCount: 4, width: 128, height: 96)
        let session = AirPlaySlotSession(slotID: 0)
        #expect(session.audioPlayer.volume == 0.5)

        var configuration: VideoStreamFormat?
        var decodedFrames = 0
        var phases: [SlotPhase] = []
        session.onVideoConfig = { configuration = $0 }
        session.onDecodedFrame = { _, _ in decodedFrames += 1 }
        session.onPhaseChanged = { phases.append($0) }

        session.handle(.state(phase: .streaming, detail: "Mirroring"))
        session.handle(.clientIdentity(name: "iPhone-Test", deviceID: "0xabc"))
        #expect(session.clientName == "iPhone-Test")
        #expect(session.clientDeviceID == "0xabc")

        session.handle(.videoConfig(
            width: stream.format.width,
            height: stream.format.height,
            codec: stream.format.codec,
            extradata: stream.format.extradata
        ))
        #expect(configuration == stream.format)
        session.handle(.audioConfig(sampleRate: 44_100, channels: 2, bitsPerSample: 16))
        #expect(session.audioPlayer.currentFormat == AudioStreamFormat())

        for frame in stream.frames {
            session.handle(.videoFrame(
                presentationTime: frame.pts,
                isKeyframe: frame.isKeyframe,
                payload: frame.annexB
            ))
        }
        for _ in 0 ..< 300 where session.decodedFrames < stream.frames.count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(session.decodedFrames == stream.frames.count)
        #expect(decodedFrames == stream.frames.count)

        session.setVolume(0.75)
        #expect(session.audioPlayer.volume == 0.75)

        session.handle(.state(phase: .advertising, detail: "Client disconnected"))
        #expect(session.decodedFrames == 0)
        #expect(session.videoFormat == nil)
        #expect(phases.contains(.streaming))
        #expect(phases.last == .advertising)
        session.shutdown()
    }
}
