import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
@testable import CastDockCore

struct SyntheticVideoFrame: Equatable {
    let pts: Int64
    let isKeyframe: Bool
    let annexB: Data
}

struct SyntheticVideoStream {
    let format: VideoStreamFormat
    let frames: [SyntheticVideoFrame]
}

private final class EncodedSampleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let codec: VideoCodec
    private var samples: [(pts: Int64, annexB: Data, isKeyframe: Bool, extradata: Data)] = []

    init(codec: VideoCodec) {
        self.codec = codec
    }

    func append(sampleBuffer: CMSampleBuffer) {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let pts = Int64(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) * 1_000_000_000.0)
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        var bytes = [UInt8](repeating: 0, count: length)
        let status = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: base)
        }
        guard status == noErr else { return }
        let avcc = Data(bytes)
        let annexB = AnnexB.annexB(fromAVCC: avcc)
        let extradata = Self.extradata(from: formatDescription, codec: codec) ?? Data()
        let key = AnnexB.isKeyframe(annexB, codec: codec)
        lock.lock()
        samples.append((pts, annexB, key, extradata))
        lock.unlock()
    }

    var sortedSamples: [(pts: Int64, annexB: Data, isKeyframe: Bool, extradata: Data)] {
        lock.lock()
        defer { lock.unlock() }
        return samples.sorted { $0.pts < $1.pts }
    }

    private static func extradata(from description: CMFormatDescription, codec: VideoCodec) -> Data? {
        switch codec {
        case .h264:
            return parameterSetsH264(from: description)
        case .hevc:
            return parameterSetsHEVC(from: description)
        }
    }

    private static func parameterSetsH264(from description: CMFormatDescription) -> Data? {
        var count = 0
        var nalHeaderLength: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &nalHeaderLength
        ) == noErr, count >= 2 else {
            return nil
        }
        var data = Data()
        for index in 0 ..< 2 {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                description,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, let pointer, size > 0 else { return nil }
            data.append(contentsOf: [0, 0, 0, 1])
            data.append(pointer, count: size)
        }
        return data
    }

    private static func parameterSetsHEVC(from description: CMFormatDescription) -> Data? {
        var count = 0
        var nalHeaderLength: Int32 = 0
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            description,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &nalHeaderLength
        ) == noErr, count >= 3 else {
            return nil
        }
        var data = Data()
        for index in 0 ..< 3 {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                description,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, let pointer, size > 0 else { return nil }
            data.append(contentsOf: [0, 0, 0, 1])
            data.append(pointer, count: size)
        }
        return data
    }
}

enum SyntheticVideoFactory {
    /// Encodes synthetic frames with VideoToolbox so decoder/renderer tests can
    /// exercise real H.264 access units, SPS/PPS and P-frames without hardware.
    static func makeH264(frameCount: Int = 6, width: Int = 160, height: Int = 120) throws -> SyntheticVideoStream {
        try make(codec: .h264, frameCount: frameCount, width: width, height: height)
    }

    static func makeHEVC(frameCount: Int = 6, width: Int = 160, height: Int = 120) throws -> SyntheticVideoStream {
        try make(codec: .hevc, frameCount: frameCount, width: width, height: height)
    }

    static func make(
        codec: VideoCodec,
        frameCount: Int = 6,
        width: Int = 160,
        height: Int = 120
    ) throws -> SyntheticVideoStream {
        var session: VTCompressionSession?
        let sourceAttributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let createStatus = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC,
            encoderSpecification: nil,
            imageBufferAttributes: sourceAttributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard createStatus == noErr, let session else {
            throw NSError(domain: "SyntheticVideoFactory", code: Int(createStatus))
        }
        defer { VTCompressionSessionInvalidate(session) }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        if codec == .h264 {
            VTSessionSetProperty(
                session,
                key: kVTCompressionPropertyKey_ProfileLevel,
                value: kVTProfileLevel_H264_Main_AutoLevel
            )
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 1_000))
        VTCompressionSessionPrepareToEncodeFrames(session)

        let collector = EncodedSampleCollector(codec: codec)
        for index in 0 ..< frameCount {
            guard let pixelBuffer = makeBGRA(width: width, height: height, frameIndex: index) else {
                throw NSError(domain: "SyntheticVideoFactory", code: -2)
            }
            let pts = CMTime(value: CMTimeValue((index + 1) * 33_333_333), timescale: 1_000_000_000)
            var properties: CFDictionary?
            if index == 0 {
                properties = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
            }
            var flagsOut = VTEncodeInfoFlags()
            let status = VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: properties,
                infoFlagsOut: &flagsOut
            ) { status, _, sampleBuffer in
                guard status == noErr, let sampleBuffer else { return }
                collector.append(sampleBuffer: sampleBuffer)
            }
            guard status == noErr else {
                throw NSError(domain: "SyntheticVideoFactory", code: Int(status))
            }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)

        let samples = collector.sortedSamples
        guard !samples.isEmpty else {
            throw NSError(domain: "SyntheticVideoFactory", code: -3)
        }
        let extradata = samples.first(where: { !$0.extradata.isEmpty })?.extradata ?? Data()
        let frames = samples.enumerated().map { index, sample -> SyntheticVideoFrame in
            var payload = sample.annexB
            if sample.isKeyframe, !extradata.isEmpty {
                // UxPlay/Patch prepends parameter sets to the first keyframe
                // when they were received out-of-band.
                payload = extradata + payload
            }
            // Keep the encoded timestamp from the sample for realistic ordering.
            _ = index
            return SyntheticVideoFrame(pts: sample.pts, isKeyframe: sample.isKeyframe, annexB: payload)
        }
        return SyntheticVideoStream(
            format: VideoStreamFormat(codec: codec, width: UInt32(width), height: UInt32(height), extradata: extradata),
            frames: frames
        )
    }

    static func makeBGRA(width: Int, height: Int, frameIndex: Int = 0) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        for y in 0 ..< height {
            let row = pointer.advanced(by: y * bytesPerRow)
            for x in 0 ..< width {
                let offset = x * 4
                row[offset] = UInt8((frameIndex * 53) % 256) // B
                row[offset + 1] = UInt8((y * 255) / max(1, height - 1)) // G
                row[offset + 2] = UInt8((x * 255) / max(1, width - 1)) // R
                row[offset + 3] = 255
            }
        }
        return pixelBuffer
    }
}
