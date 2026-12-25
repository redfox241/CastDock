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
    case cameraPermissionDenied
    case cannotAddInput
    case cannotAddVideoOutput
    case cannotAddAudioOutput
    case invalidAudioFormat
    case noVideoFrames

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound: "未找到 USB 镜像设备（请用数据线连接并解锁 iPhone；若手机询问“要信任此电脑吗？”，请点“信任”）"
        case .cameraPermissionDenied: "未获得相机权限：请到 系统设置 → 隐私与安全性 → 相机 中允许 CastDock 访问"
        case .cannotAddInput: "无法添加 USB 视频输入"
        case .cannotAddVideoOutput: "无法添加 USB 视频输出"
        case .cannotAddAudioOutput: "无法添加 USB 音频输出"
        case .invalidAudioFormat: "USB 设备不支持可用的 PCM 音频格式"
        case .noVideoFrames: "未收到 USB 画面：请解锁 iPhone 并保持屏幕点亮，确认已点“信任”，稍后会自动重试"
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
    private var _hasReceivedVideoFrame = false
    private var errorReportedForAudio = false
    private let sessionBox = AVFoundationCaptureSessionBox()
    // Keep strong references to the data outputs (the delegate is not
    // retained by AVFoundation) and reuse them across in-place retries.
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.castdock.usb.capture.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.castdock.usb.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.castdock.usb.capture.audio", qos: .userInteractive)
    private var configured = false
    /// Incremented on every start/stop; stale permission callbacks and queued
    /// session work compare against it so a stopped request never starts.
    private var startToken = 0
    private var runtimeErrorObserver: NSObjectProtocol?

    public init(identity: DeviceIdentity) {
        self.identity = identity
        super.init()
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self,
                  let session = notification.object as? AVCaptureSession,
                  session === self.sessionBox.session
            else { return }
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self.handleRuntimeError(error)
        }
    }

    deinit {
        if let runtimeErrorObserver {
            NotificationCenter.default.removeObserver(runtimeErrorObserver)
        }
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

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            break
        case .denied, .restricted:
            throw USBCaptureError.cameraPermissionDenied
        @unknown default:
            throw USBCaptureError.cameraPermissionDenied
        }

        lock.lock()
        startToken += 1
        let token = startToken
        lock.unlock()
        requestAuthorizationAndStart(device: device, token: token)
    }

    public func stop() {
        lock.lock()
        startToken += 1
        let wasCapturing = _isCapturing
        _isCapturing = false
        lock.unlock()
        let sessionBox = self.sessionBox
        sessionQueue.async {
            let session = sessionBox.session
            if session.isRunning {
                session.stopRunning()
            }
        }
        if wasCapturing {
            events.onCaptureStateChanged?(false)
        }
    }

    // MARK: - Authorization & start

    private func isCurrentToken(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return token == startToken
    }

    private func isCapturingAndCurrent(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return token == startToken && _isCapturing
    }

    private func requestAuthorizationAndStart(device: AVCaptureDevice, token: Int) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            // `.notDetermined`: mirror MirDock — request the Camera permission
            // once, then start directly; muxed screen audio doesn't need a
            // separate microphone prompt (and no NSMicrophoneUsageDescription
            // was required in the reference implementation).
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self, self.isCurrentToken(token) else { return }
                guard granted else {
                    self.failStart(USBCaptureError.cameraPermissionDenied, token: token)
                    return
                }
                self.beginCapturing(device: device, token: token)
            }
            return
        }
        beginCapturing(device: device, token: token)
    }

    private func beginCapturing(device: AVCaptureDevice, token: Int) {
        lock.lock()
        guard token == startToken else {
            lock.unlock()
            return
        }
        _isCapturing = true
        _hasReceivedVideoFrame = false
        errorReportedForAudio = false
        lock.unlock()

        let sessionBox = self.sessionBox
        sessionQueue.async { [weak self] in
            guard let self, self.isCapturingAndCurrent(token) else { return }
            do {
                if !self.configured {
                    try self.configure(device: device)
                    self.configured = true
                }
                guard self.isCapturingAndCurrent(token) else { return }
                if !sessionBox.session.isRunning {
                    sessionBox.session.startRunning()
                }
                guard self.isCapturingAndCurrent(token) else {
                    if sessionBox.session.isRunning {
                        sessionBox.session.stopRunning()
                    }
                    return
                }
                NSLog("[CastDock] USB capture started: %@", device.localizedName)
                self.events.onCaptureStateChanged?(true)
                // startRunning() does not throw when CoreMediaIO rejects the
                // stream graph (for example "valeria connection not seen"
                // while the iPhone is locked). Watch for a first frame and
                // fail the session so the coordinator can retry.
                self.sessionQueue.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                    self?.checkFirstFrameWatchdog(token: token)
                }
            } catch {
                self.configured = false
                self.failStart(error, token: token)
            }
        }
    }

    private func checkFirstFrameWatchdog(token: Int) {
        lock.lock()
        let failed = token == startToken && _isCapturing && !_hasReceivedVideoFrame
        lock.unlock()
        guard failed else { return }
        NSLog("[CastDock] USB capture produced no video frames within 5s")
        failStart(USBCaptureError.noVideoFrames, token: token)
    }

    private func handleRuntimeError(_ error: NSError?) {
        NSLog(
            "[CastDock] USB capture runtime error: %@",
            error?.localizedDescription ?? "unknown"
        )
        lock.lock()
        let token = startToken
        let active = _isCapturing
        lock.unlock()
        guard active else { return }
        failStart(USBCaptureError.noVideoFrames, token: token)
    }

    private func failStart(_ error: Error, token: Int) {
        lock.lock()
        guard token == startToken else {
            lock.unlock()
            return
        }
        _isCapturing = false
        lock.unlock()
        let sessionBox = self.sessionBox
        sessionQueue.async { [weak self] in
            let oldSession = sessionBox.session
            if oldSession.isRunning {
                oldSession.stopRunning()
            }
            oldSession.beginConfiguration()
            for output in oldSession.outputs {
                oldSession.removeOutput(output)
            }
            for input in oldSession.inputs {
                oldSession.removeInput(input)
            }
            oldSession.commitConfiguration()
            sessionBox.replaceSession()
            self?.configured = false
        }
        events.onError?(error.localizedDescription)
        events.onCaptureStateChanged?(false)
    }

    private func findDevice() -> AVCaptureDevice? {
        // CoreMediaIO publishes screen devices on the main run loop; this is
        // called from the coordinator's main-actor path.
        _ = CoreMediaIOScreenCapture.enable()
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        let devices = discovery.devices.filter(USBScreenDeviceFilter.isPhoneScreenDevice)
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
        let videoOutput = self.videoOutput
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)

        let audioOutput = self.audioOutput
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)

        let session = sessionBox.session
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        guard session.canAddInput(input) else { throw USBCaptureError.cannotAddInput }
        session.addInput(input)
        guard session.canAddOutput(videoOutput) else { throw USBCaptureError.cannotAddVideoOutput }
        session.addOutput(videoOutput)
        if let connection = videoOutput.connection(with: .video) {
            let frameDuration = CMTime(value: 1, timescale: 60)
            if connection.isVideoMinFrameDurationSupported {
                connection.videoMinFrameDuration = frameDuration
            }
            if connection.isVideoMaxFrameDurationSupported {
                connection.videoMaxFrameDuration = frameDuration
            }
        }

        // Audio is best-effort (like MirDock): if the device/session cannot
        // attach an audio data output, video mirroring still starts.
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
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }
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
            lock.lock()
            _hasReceivedVideoFrame = true
            lock.unlock()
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
    private let lock = NSLock()
    private var current = AVCaptureSession()

    var session: AVCaptureSession {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// Replaces the session after a failed start so a retry configures a clean
    /// graph instead of reusing a torn-down one.
    func replaceSession() {
        lock.lock()
        current = AVCaptureSession()
        lock.unlock()
    }
}
