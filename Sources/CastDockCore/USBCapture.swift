@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

public struct USBPCMSample: Equatable, Sendable {
    public let data: Data
    public let format: AudioStreamFormat
    public let presentationTime: Int64

    public init(data: Data, format: AudioStreamFormat, presentationTime: Int64) {
        self.data = data
        self.format = format
        self.presentationTime = presentationTime
    }
}

public enum USBPCMSampleExtractor {
    /// Extracts interleaved 16-bit LPCM from a capture audio CMSampleBuffer.
    /// Big-endian 16-bit samples are normalized to little-endian.
    public static func extract(from sampleBuffer: CMSampleBuffer) -> USBPCMSample? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
        else {
            return nil
        }
        let asbd = asbdPointer.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) == 0,
              (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0,
              asbd.mBitsPerChannel == 16,
              asbd.mChannelsPerFrame > 0,
              asbd.mChannelsPerFrame <= UInt32(UInt16.max),
              asbd.mSampleRate > 0,
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer)
        else {
            return nil
        }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0, length % 2 == 0 else { return nil }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(
                dataBuffer,
                atOffset: 0,
                dataLength: length,
                destination: base
            )
        }
        guard status == noErr else { return nil }

        if (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0 {
            data.withUnsafeMutableBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var index = 0
                while index + 1 < bytes.count {
                    let first = bytes[index]
                    bytes[index] = bytes[index + 1]
                    bytes[index + 1] = first
                    index += 2
                }
            }
        }

        let seconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let presentationTime = seconds.isFinite ? Int64((seconds * 1_000_000_000.0).rounded()) : 0
        let format = AudioStreamFormat(
            sampleRate: asbd.mSampleRate,
            channels: UInt16(asbd.mChannelsPerFrame),
            bitsPerSample: UInt16(asbd.mBitsPerChannel)
        )
        return USBPCMSample(data: data, format: format, presentationTime: presentationTime)
    }
}

public struct USBCaptureEvents: Sendable {
    public var onVideoFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    public var onAudioPCM: (@Sendable (USBPCMSample) -> Void)?
    public var onError: (@Sendable (String) -> Void)?
    public var onCaptureStateChanged: (@Sendable (Bool) -> Void)?

    public init(
        onVideoFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? = nil,
        onAudioPCM: (@Sendable (USBPCMSample) -> Void)? = nil,
        onError: (@Sendable (String) -> Void)? = nil,
        onCaptureStateChanged: (@Sendable (Bool) -> Void)? = nil
    ) {
        self.onVideoFrame = onVideoFrame
        self.onAudioPCM = onAudioPCM
        self.onError = onError
        self.onCaptureStateChanged = onCaptureStateChanged
    }
}

public protocol USBCaptureSessionControlling: AnyObject, Sendable {
    var identity: DeviceIdentity { get }
    var isCapturing: Bool { get }
    var events: USBCaptureEvents { get set }
    func start() throws
    func stop()
}

public protocol USBCaptureSessionCreating: Sendable {
    func makeController(for identity: DeviceIdentity) -> any USBCaptureSessionControlling
}

public struct AVFoundationUSBCaptureFactory: USBCaptureSessionCreating {
    public init() {}

    public func makeController(for identity: DeviceIdentity) -> any USBCaptureSessionControlling {
        AVFoundationUSBCaptureController(identity: identity)
    }
}

public enum USBCaptureError: Error, LocalizedError, Equatable, Sendable {
    case deviceNotFound
    case cannotAddInput
    case cannotAddVideoOutput
    case cannotAddAudioOutput
    case invalidAudioFormat

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound: "未找到 USB 镜像设备"
        case .cannotAddInput: "无法添加 USB 视频输入"
        case .cannotAddVideoOutput: "无法添加 USB 视频输出"
        case .cannotAddAudioOutput: "无法添加 USB 音频输出"
        case .invalidAudioFormat: "USB 设备不支持可用的 PCM 音频格式"
        }
    }
}

/// AVFoundation capture controller for a USB-connected iOS device exposed as a
/// muxed device. Video frames are delivered as BGRA CVPixelBuffers and audio as
/// interleaved S16LE PCM samples on dedicated capture queues.
public final class AVFoundationUSBCaptureController: NSObject, USBCaptureSessionControlling, @unchecked Sendable {
    public let identity: DeviceIdentity

    private let lock = NSLock()
    private var _events = USBCaptureEvents()
    private var _isCapturing = false
    private var errorReportedForAudio = false
    private let sessionBox = AVFoundationCaptureSessionBox()
    private let sessionQueue = DispatchQueue(label: "com.castdock.usb.capture.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.castdock.usb.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.castdock.usb.capture.audio", qos: .userInteractive)
    private var configured = false

    public init(identity: DeviceIdentity) {
        self.identity = identity
    }

    public var events: USBCaptureEvents {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _events
        }
        set {
            lock.lock()
            _events = newValue
            lock.unlock()
        }
    }

    public var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCapturing
    }

    public func start() throws {
        guard let device = findDevice() else {
            throw USBCaptureError.deviceNotFound
        }
        if !configured {
            try configure(device: device)
            configured = true
        }
        lock.lock()
        _isCapturing = true
        errorReportedForAudio = false
        lock.unlock()
        let sessionBox = self.sessionBox
        sessionQueue.async {
            if !sessionBox.session.isRunning {
                sessionBox.session.startRunning()
            }
        }
        events.onCaptureStateChanged?(true)
    }

    public func stop() {
        lock.lock()
        let wasCapturing = _isCapturing
        _isCapturing = false
        lock.unlock()
        let sessionBox = self.sessionBox
        sessionQueue.async {
            if sessionBox.session.isRunning {
                sessionBox.session.stopRunning()
            }
        }
        if wasCapturing {
            events.onCaptureStateChanged?(false)
        }
    }

    private func findDevice() -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        let devices = discovery.devices
        if let identifier = identity.identifier, !identifier.isEmpty,
           let match = devices.first(where: { $0.uniqueID == identifier })
        {
            return match
        }
        if let nameMatch = devices.first(where: { $0.localizedName == identity.name }) {
            return nameMatch
        }
        return devices.count == 1 ? devices.first : nil
    }

    private func configure(device: AVCaptureDevice) throws {
        let input = try AVCaptureDeviceInput(device: device)
        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)

        let audioOutput = AVCaptureAudioDataOutput()
        audioOutput.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)

        let session = sessionBox.session
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        guard session.canAddInput(input) else { throw USBCaptureError.cannotAddInput }
        session.addInput(input)
        guard session.canAddOutput(videoOutput) else { throw USBCaptureError.cannotAddVideoOutput }
        session.addOutput(videoOutput)
        guard session.canAddOutput(audioOutput) else { throw USBCaptureError.cannotAddAudioOutput }
        session.addOutput(audioOutput)
    }
}

extension AVFoundationUSBCaptureController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // Runs on videoQueue/audioQueue; `events` snapshot is thread-safe.
        if output is AVCaptureVideoDataOutput {
            guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            events.onVideoFrame?(imageBuffer, pts)
        } else if output is AVCaptureAudioDataOutput {
            if let sample = USBPCMSampleExtractor.extract(from: sampleBuffer) {
                events.onAudioPCM?(sample)
            } else {
                lock.lock()
                let shouldReport = !errorReportedForAudio
                errorReportedForAudio = true
                lock.unlock()
                if shouldReport {
                    events.onError?(USBCaptureError.invalidAudioFormat.localizedDescription)
                }
            }
        }
    }
}

/// UI-facing state for one USB mirrored device.
public struct USBMirrorDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public var identity: DeviceIdentity
    public var isCapturing: Bool
    public var frameCount: Int
    public var audioBufferCount: Int
    public var error: String?

    public init(
        id: String,
        identity: DeviceIdentity,
        isCapturing: Bool = false,
        frameCount: Int = 0,
        audioBufferCount: Int = 0,
        error: String? = nil
    ) {
        self.id = id
        self.identity = identity
        self.isCapturing = isCapturing
        self.frameCount = frameCount
        self.audioBufferCount = audioBufferCount
        self.error = error
    }
}

private final class AVFoundationCaptureSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
}
