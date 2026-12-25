import CoreMedia
import CoreVideo
import Foundation

/// Per-slot native media pipeline: consumes bridge messages, drives the
/// VideoToolbox decoder and AVAudioEngine PCM player, and forwards decoded
/// pixel buffers to the UI layer on the main actor.
@MainActor
public final class AirPlaySlotSession {
    public let slotID: Int
    public let decoder: VideoToolboxDecoder
    public let audioPlayer: AudioPCMPlayer

    public private(set) var videoFormat: VideoStreamFormat?
    public private(set) var clientName: String?
    public private(set) var clientDeviceID: String?
    public private(set) var phase: SlotPhase = .idle

    public var onDecodedFrame: ((CVPixelBuffer, CMTime) -> Void)?
    public var onVideoConfig: ((VideoStreamFormat) -> Void)?
    public var onClientIdentity: ((String?, String?) -> Void)?
    public var onPhaseChanged: ((SlotPhase) -> Void)?
    public var onFrameCountChanged: ((Int) -> Void)?

    private var decodedFrameCount = 0

    public init(slotID: Int, volume: Float = AudioPCMPlayer.defaultVolume) {
        self.slotID = slotID
        decoder = VideoToolboxDecoder()
        audioPlayer = AudioPCMPlayer(volume: volume)

        decoder.onFrame = { [weak self] pixelBuffer, pts in
            let box = SendablePixelBuffer(value: pixelBuffer)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.decodedFrameCount += 1
                self.onFrameCountChanged?(self.decodedFrameCount)
                self.onDecodedFrame?(box.value, pts)
            }
        }
    }

    public var decodedFrames: Int { decodedFrameCount }

    public func setVolume(_ value: Float) {
        audioPlayer.setVolume(value)
    }

    /// Entry point for every message forwarded by `AirPlaySlotManager`.
    public func handle(_ message: BridgeMessage) {
        switch message {
        case .hello:
            break

        case let .state(newPhase, _):
            phase = newPhase
            if newPhase == .advertising || newPhase == .idle ||
                newPhase == .stopped || newPhase == .failed
            {
                resetMediaForDisconnect()
            }
            onPhaseChanged?(newPhase)

        case let .clientIdentity(name, deviceID):
            if let name, !name.isEmpty { clientName = name }
            if let deviceID, !deviceID.isEmpty { clientDeviceID = deviceID }
            onClientIdentity?(clientName, clientDeviceID)

        case let .videoConfig(width, height, codec, extradata):
            let format = VideoStreamFormat(
                codec: codec,
                width: width,
                height: height,
                extradata: extradata
            )
            videoFormat = format
            decoder.configure(format: format)
            onVideoConfig?(format)

        case let .videoFrame(pts, isKeyframe, payload):
            decoder.decode(pts: pts, isKeyframe: isKeyframe, annexB: payload)

        case let .audioConfig(sampleRate, channels, bitsPerSample):
            audioPlayer.configure(
                sampleRate: sampleRate,
                channels: channels,
                bitsPerSample: bitsPerSample
            )

        case let .audioPCM(pts, data):
            audioPlayer.enqueue(pcm: data, presentationTime: pts)

        case .heartbeat, .log:
            break
        }
    }

    public func shutdown() {
        decoder.reset()
        audioPlayer.stop()
    }

    private func resetMediaForDisconnect() {
        decoder.reset()
        audioPlayer.stop()
        videoFormat = nil
        decodedFrameCount = 0
        onFrameCountChanged?(0)
    }
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
}
