import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public enum VideoDecoderError: Error, Equatable, Sendable {
    case invalidFormat
    case missingParameterSets
    case formatDescriptionFailed(OSStatus)
    case sessionCreateFailed(OSStatus)
    case blockBufferFailed(OSStatus)
    case sampleBufferFailed(OSStatus)
    case decodeFailed(OSStatus)
    case invalidNALU
}

public struct VideoStreamFormat: Equatable, Sendable {
    public var codec: VideoCodec
    public var width: UInt32
    public var height: UInt32
    public var extradata: Data

    public init(codec: VideoCodec, width: UInt32, height: UInt32, extradata: Data = Data()) {
        self.codec = codec
        self.width = width
        self.height = height
        self.extradata = extradata
    }
}

public struct VideoDecoderStatistics: Equatable, Sendable {
    public var decodedFrames: Int = 0
    public var droppedFrames: Int = 0
    public var decodeErrors: Int = 0
    public var formatRebuilds: Int = 0
}

/// Native VideoToolbox decoder for compressed H.264/H.265 frames received from
/// the UxPlay bridge. All state is confined to `queue`; decoded frames are
/// delivered through `onFrame` on the same queue.
public final class VideoToolboxDecoder: @unchecked Sendable {
    public let queue = DispatchQueue(label: "com.castdock.video.decoder", qos: .userInteractive)

    /// Called on `queue` for each decoded frame. The pixel buffer is a valid
    /// IOSurface-backed CVPixelBuffer owned by the callback invocation.
    public var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    public var onError: (@Sendable (VideoDecoderError) -> Void)?

    private var format: VideoStreamFormat?
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?
    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var stats = VideoDecoderStatistics()

    public init() {}

    deinit {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
    }

    public var statistics: VideoDecoderStatistics {
        queue.sync { stats }
    }

    /// Updates stream configuration. A new configuration always resets the
    /// decompression session; parameter sets are pulled from `extradata` (if
    /// present) or extracted from the first keyframe that carries them.
    public func configure(format: VideoStreamFormat) {
        queue.async { [weak self] in
            self?.configureOnQueue(format)
        }
    }

    /// Submits one access unit. `annexB` may include VPS/SPS/PPS NAL units.
    public func decode(pts: Int64, isKeyframe: Bool, annexB: Data) {
        queue.async { [weak self] in
            self?.decodeOnQueue(pts: pts, isKeyframe: isKeyframe, annexB: annexB)
        }
    }

    public func flush() {
        queue.async { [weak self] in
            guard let self, let session = self.session else { return }
            VTDecompressionSessionFinishDelayedFrames(session)
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
    }

    public func reset() {
        queue.async { [weak self] in
            self?.resetOnQueue()
        }
    }

    private func configureOnQueue(_ newFormat: VideoStreamFormat) {
        resetOnQueue()
        format = newFormat
        let sets = AnnexB.parameterSets(in: newFormat.extradata, codec: newFormat.codec)
        vps = sets.vps
        sps = sets.sps
        pps = sets.pps
        if hasCompleteParameterSets {
            _ = buildFormatDescriptionAndSession()
        }
    }

    private func resetOnQueue() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
        vps = nil
        sps = nil
        pps = nil
        format = nil
    }

    private var hasCompleteParameterSets: Bool {
        guard let format else { return false }
        switch format.codec {
        case .h264:
            return sps != nil && pps != nil
        case .hevc:
            return vps != nil && sps != nil && pps != nil
        }
    }

    private func buildFormatDescriptionAndSession() -> Bool {
        guard let format else { return false }
        let description: CMVideoFormatDescription?
        switch format.codec {
        case .h264:
            guard let sps, let pps else { return false }
            description = Self.makeH264FormatDescription(sps: sps, pps: pps)
        case .hevc:
            guard let vps, let sps, let pps else { return false }
            description = Self.makeHEVCFormatDescription(vps: vps, sps: sps, pps: pps)
        }
        guard let description else {
            onError?(.formatDescriptionFailed(-1))
            return false
        }

        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var newSession: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        guard status == noErr, let newSession else {
            onError?(.sessionCreateFailed(status))
            return false
        }

        formatDescription = description
        session = newSession
        stats.formatRebuilds += 1
        return true
    }

    private func decodeOnQueue(pts: Int64, isKeyframe: Bool, annexB: Data) {
        guard format != nil else {
            stats.droppedFrames += 1
            return
        }
        guard !annexB.isEmpty else {
            stats.droppedFrames += 1
            return
        }

        // Pull parameter sets from in-band NALs when configuration omitted them
        // or when a new stream starts on a keyframe.
        let inBand = AnnexB.parameterSets(in: annexB, codec: format!.codec)
        var gainedParameterSets = false
        if let inBandVPS = inBand.vps, vps == nil || (isKeyframe && vps != inBandVPS) {
            vps = inBandVPS
            gainedParameterSets = true
        }
        if let inBandSPS = inBand.sps, sps == nil || (isKeyframe && sps != inBandSPS) {
            sps = inBandSPS
            gainedParameterSets = true
        }
        if let inBandPPS = inBand.pps, pps == nil || (isKeyframe && pps != inBandPPS) {
            pps = inBandPPS
            gainedParameterSets = true
        }
        if gainedParameterSets {
            if let oldSession = session {
                VTDecompressionSessionInvalidate(oldSession)
            }
            session = nil
            formatDescription = nil
        }

        if session == nil {
            if hasCompleteParameterSets {
                guard buildFormatDescriptionAndSession() else {
                    stats.droppedFrames += 1
                    return
                }
            } else {
                // A P-frame cannot be decoded before the keyframe that carries
                // parameter sets; drop it and wait for the next IDR/IRAP. Once
                // configured, every subsequent P-frame is decoded.
                stats.droppedFrames += 1
                return
            }
        }
        decodeWithCurrentSession((pts, isKeyframe, annexB))
    }

    private func decodeWithCurrentSession(_ frame: (pts: Int64, isKeyframe: Bool, annexB: Data)) {
        guard let session, let formatDescription, let format else {
            stats.droppedFrames += 1
            return
        }

        let avcc = AnnexB.avccAccessUnit(from: frame.annexB)
        guard !avcc.isEmpty else {
            stats.droppedFrames += 1
            return
        }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            stats.decodeErrors += 1
            onError?(.blockBufferFailed(blockStatus))
            return
        }
        let replaceStatus = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: avcc.count
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            stats.decodeErrors += 1
            onError?(.blockBufferFailed(replaceStatus))
            return
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: frame.pts, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = avcc.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            stats.decodeErrors += 1
            onError?(.sampleBufferFailed(sampleStatus))
            return
        }

        let codec = format.codec
        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: &infoFlags
        ) { [weak self] status, _, imageBuffer, pts, _ in
            guard let self else { return }
            if status != noErr {
                self.stats.decodeErrors += 1
                self.onError?(.decodeFailed(status))
                return
            }
            guard let imageBuffer else {
                self.stats.droppedFrames += 1
                return
            }
            // A dropped P-frame on a broken reference chain requires the next
            // keyframe to rebuild the decoder state.
            if codec == .h264 || codec == .hevc {
                self.stats.decodedFrames += 1
            }
            self.onFrame?(imageBuffer, pts)
        }
        if decodeStatus != noErr {
            stats.decodeErrors += 1
            onError?(.decodeFailed(decodeStatus))
        }
    }

    private static func makeH264FormatDescription(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var description: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsBase = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsRaw.bindMemory(to: UInt8.self).baseAddress
                else { return -1 }
                let pointers = [spsBase, ppsBase]
                let sizes = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { pointerBuffer in
                    sizes.withUnsafeBufferPointer { sizeBuffer in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: pointerBuffer.baseAddress!,
                            parameterSetSizes: sizeBuffer.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &description
                        )
                    }
                }
            }
        }
        return status == noErr ? description : nil
    }

    private static func makeHEVCFormatDescription(vps: Data, sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var description: CMVideoFormatDescription?
        var combined = Data()
        var offsets: [Int] = []
        var sizes: [Int] = []
        for set in [vps, sps, pps] {
            offsets.append(combined.count)
            sizes.append(set.count)
            combined.append(set)
        }
        let status: OSStatus = combined.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            let pointers = offsets.map { base.advanced(by: $0) }
            return pointers.withUnsafeBufferPointer { pointerBuffer in
                sizes.withUnsafeBufferPointer { sizeBuffer in
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: pointerBuffer.baseAddress!,
                        parameterSetSizes: sizeBuffer.baseAddress!,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &description
                    )
                }
            }
        }
        return status == noErr ? description : nil
    }
}
