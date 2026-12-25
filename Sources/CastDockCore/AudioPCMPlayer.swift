import AVFoundation
import Foundation

public struct AudioStreamFormat: Equatable, Sendable {
    public var sampleRate: Double
    public var channels: UInt16
    public var bitsPerSample: UInt16

    public init(sampleRate: Double = 44_100, channels: UInt16 = 2, bitsPerSample: UInt16 = 16) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bitsPerSample
    }
}

public enum AudioPCMError: Error, Equatable, Sendable {
    case invalidFormat
    case emptyBuffer
}

/// Converts interleaved little-endian PCM from the bridge into float samples
/// suitable for `AVAudioPCMBuffer` (standard non-interleaved float format).
public enum AudioPCMConverter {
    public static func frameCount(for data: Data, format: AudioStreamFormat) -> Int {
        let bytesPerSample = Int(format.bitsPerSample / 8)
        let bytesPerFrame = bytesPerSample * Int(format.channels)
        guard bytesPerSample > 0, bytesPerFrame > 0 else { return 0 }
        return data.count / bytesPerFrame
    }

    /// Decodes S16LE stereo/multi-channel PCM into per-channel float arrays in
    /// the range [-1, 1).
    public static func decodeS16LE(
        _ data: Data,
        format: AudioStreamFormat
    ) throws -> [[Float]] {
        guard format.bitsPerSample == 16, format.channels > 0 else {
            throw AudioPCMError.invalidFormat
        }
        let channelCount = Int(format.channels)
        let frames = frameCount(for: data, format: format)
        guard frames > 0 else { throw AudioPCMError.emptyBuffer }
        var channels = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channelCount)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var offset = 0
            for frame in 0 ..< frames {
                for channel in 0 ..< channelCount {
                    let lo = UInt16(bytes[offset])
                    let hi = UInt16(bytes[offset + 1]) << 8
                    let sample = Int16(bitPattern: lo | hi)
                    channels[channel][frame] = Float(sample) / 32768.0
                    offset += 2
                }
            }
        }
        return channels
    }
}

/// Native PCM playback using AVAudioEngine + AVAudioPlayerNode.
///
/// AudioEngine is created lazily on the first PCM buffer; all engine/player
/// access is serialized on `queue`. Volume defaults to 0.5 (50%).
public final class AudioPCMPlayer: @unchecked Sendable {
    public static let defaultVolume: Float = 0.5

    private let queue = DispatchQueue(label: "com.castdock.audio.player", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var engineFormat: AVAudioFormat?
    private var format = AudioStreamFormat()
    private var _volume: Float = AudioPCMPlayer.defaultVolume
    private var _scheduledBufferCount = 0
    private var _scheduledFrameCount: Int64 = 0
    private var _lastError: String?
    private var _engineRunning = false

    public init(volume: Float = AudioPCMPlayer.defaultVolume) {
        _volume = Self.clamp(volume)
    }

    public var volume: Float {
        queue.sync { _volume }
    }

    public var currentFormat: AudioStreamFormat {
        queue.sync { format }
    }

    public var scheduledBufferCount: Int {
        queue.sync { _scheduledBufferCount }
    }

    public var scheduledFrameCount: Int64 {
        queue.sync { _scheduledFrameCount }
    }

    public var lastError: String? {
        queue.sync { _lastError }
    }

    public var isEngineRunning: Bool {
        queue.sync { _engineRunning }
    }

    /// Updates stream format. If it differs from the active engine format, the
    /// engine is torn down and recreated lazily on the next buffer.
    public func configure(sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16) {
        queue.async { [weak self] in
            guard let self else { return }
            let newFormat = AudioStreamFormat(
                sampleRate: Double(sampleRate),
                channels: channels,
                bitsPerSample: bitsPerSample
            )
            guard newFormat != self.format else { return }
            self.format = newFormat
            self.tearDownEngineOnQueue()
        }
    }

    public func setVolume(_ value: Float) {
        queue.async { [weak self] in
            guard let self else { return }
            self._volume = Self.clamp(value)
            self.player?.volume = self._volume
        }
    }

    public func enqueue(pcm: Data, presentationTime _: Int64 = 0) {
        queue.async { [weak self] in
            self?.enqueueOnQueue(pcm)
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.tearDownEngineOnQueue()
        }
    }

    public func resetStatistics() {
        queue.sync {
            _scheduledBufferCount = 0
            _scheduledFrameCount = 0
            _lastError = nil
        }
    }

    private func enqueueOnQueue(_ pcm: Data) {
        guard format.bitsPerSample == 16, format.channels > 0 else {
            _lastError = AudioPCMError.invalidFormat.localizedDescription
            return
        }
        let frames = AudioPCMConverter.frameCount(for: pcm, format: format)
        guard frames > 0 else {
            _lastError = AudioPCMError.emptyBuffer.localizedDescription
            return
        }
        guard let samples = try? AudioPCMConverter.decodeS16LE(pcm, format: format),
              let avFormat = AVAudioFormat(
                  standardFormatWithSampleRate: format.sampleRate,
                  channels: AVAudioChannelCount(format.channels)
              ),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: avFormat,
                  frameCapacity: AVAudioFrameCount(frames)
              ),
              let channels = buffer.floatChannelData
        else {
            _lastError = AudioPCMError.invalidFormat.localizedDescription
            return
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for (channelIndex, channelSamples) in samples.enumerated() {
            channels[channelIndex].update(from: channelSamples, count: frames)
        }

        guard ensureEngineStartedOnQueue(format: avFormat) else {
            return
        }
        guard let player else { return }
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        _scheduledBufferCount += 1
        _scheduledFrameCount += Int64(frames)
    }

    private func ensureEngineStartedOnQueue(format avFormat: AVAudioFormat) -> Bool {
        if let existingFormat = engineFormat, existingFormat != avFormat {
            tearDownEngineOnQueue()
        }
        if engine == nil {
            let newEngine = AVAudioEngine()
            let newPlayer = AVAudioPlayerNode()
            newEngine.attach(newPlayer)
            newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: avFormat)
            newPlayer.volume = _volume
            engine = newEngine
            player = newPlayer
            engineFormat = avFormat
        }
        guard let engine, let player else { return false }
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                _lastError = "AVAudioEngine start failed: \(error.localizedDescription)"
                _engineRunning = false
                return false
            }
        }
        if !player.isPlaying {
            player.play()
        }
        _engineRunning = engine.isRunning
        return _engineRunning
    }

    private func tearDownEngineOnQueue() {
        player?.stop()
        engine?.stop()
        engine?.reset()
        engine = nil
        player = nil
        engineFormat = nil
        _engineRunning = false
    }

    private static func clamp(_ value: Float) -> Float {
        min(1, max(0, value))
    }
}
