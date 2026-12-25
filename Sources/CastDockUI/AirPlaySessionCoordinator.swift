import AppKit
import Combine
import CoreMedia
import CoreVideo
import CastDockCore

@MainActor
private final class USBManagedSession {
    let key: String
    let identity: DeviceIdentity
    let controller: any USBCaptureSessionControlling
    let audioPlayer: AudioPCMPlayer
    let window: MirrorVideoWindowController
    var frameCount = 0
    var audioBufferCount = 0
    var error: String?
    var lastAudioFormat: AudioStreamFormat?

    init(
        key: String,
        identity: DeviceIdentity,
        controller: any USBCaptureSessionControlling,
        audioPlayer: AudioPCMPlayer,
        window: MirrorVideoWindowController
    ) {
        self.key = key
        self.identity = identity
        self.controller = controller
        self.audioPlayer = audioPlayer
        self.window = window
    }
}

private struct SendableUSBFrame: @unchecked Sendable {
    let value: CVPixelBuffer
}

/// Connects `AirPlaySlotManager` and USB capture to per-slot native media
/// sessions, independent video windows, warning detection, BLE HID control and
/// remote actions.
@MainActor
public final class AirPlaySessionCoordinator: ObservableObject {
    @Published public private(set) var volumes: [Int: Float] = [:]
    @Published public private(set) var decodedFrames: [Int: Int] = [:]
    @Published public private(set) var samePhoneWarnings: [SamePhoneWarning] = []
    @Published public private(set) var usbDevices: [USBMirrorDevice] = []
    @Published public private(set) var usbCameraAuthorized: Bool = true
    @Published public private(set) var bluetoothState: BLEHIDState = .idle

    /// Opt-in short-drama ad auto-advance. Disabled until explicitly enabled in
    /// Settings; persisted in `UserDefaults`.
    @Published public private(set) var adAutoAdvanceEnabled: Bool = false
    @Published public private(set) var adAutoAdvancePhase: AdAutoAdvancePhase = .idle
    @Published public private(set) var adAutoAdvanceStatusText: String = "未开启"

    public let usbMonitor: USBDeviceMonitor
    public let usbCaptureFactory: any USBCaptureSessionCreating
    public let bleHID: (any BLEHIDControlling)?
    public let adTextRecognizer: any AdTextRecognizing
    /// M4 BLE HID installs the default sender; tests or future transports can
    /// override this closure.
    public var remoteControlHandler: ((Int, RemoteControlAction) -> Bool)?

    private weak var manager: AirPlaySlotManager?
    private var sessions: [Int: AirPlaySlotSession] = [:]
    private var windows: [Int: MirrorVideoWindowController] = [:]
    private var decodedFramePublishTimes: [Int: TimeInterval] = [:]
    private var decodedFramePublishTasks: [Int: Task<Void, Never>] = [:]
    private var usbSessions: [String: USBManagedSession] = [:]
    private var usbRetryTasks: [String: Task<Void, Never>] = [:]
    /// Delay before retrying a failed/not-yet-ready USB mirror session.
    /// MirDock retries failed USB sessions; tests may lower this value.
    public var usbAutoRetryDelay: TimeInterval = 2.0
    private var cancellables = Set<AnyCancellable>()

    private let adPreferences: UserDefaults
    private let adOCRQueue = DispatchQueue(label: "com.castdock.ad.ocr", qos: .utility)
    private let adSampleInterval: TimeInterval = 0.5
    private var adDetector = AdAutoAdvanceDetector()
    private var adLastAnalysisTime: TimeInterval = -(.infinity)
    private var adOCRInFlight = false
    private var adAnalysisGeneration = 0
    private var adAutoSwipeTask: Task<Void, Never>?
    private var adSwipeLastPoint = NormalizedInputPoint(x: 0.5, y: 0.24)

    private enum AdSwipeReason {
        case adCountdownEnded
        case manualTest
    }

    public convenience init(
        usbMonitor: USBDeviceMonitor = USBDeviceMonitor(),
        usbCaptureFactory: any USBCaptureSessionCreating = AVFoundationUSBCaptureFactory(),
        bleHID: (any BLEHIDControlling)? = nil
    ) {
        self.init(
            usbMonitor: usbMonitor,
            usbCaptureFactory: usbCaptureFactory,
            bleHID: bleHID,
            adTextRecognizer: VisionAdTextRecognizer(),
            adPreferences: .standard
        )
    }

    public init(
        usbMonitor: USBDeviceMonitor,
        usbCaptureFactory: any USBCaptureSessionCreating,
        bleHID: (any BLEHIDControlling)?,
        adTextRecognizer: any AdTextRecognizing,
        adPreferences: UserDefaults
    ) {
        self.usbMonitor = usbMonitor
        self.usbCaptureFactory = usbCaptureFactory
        self.bleHID = bleHID
        self.adTextRecognizer = adTextRecognizer
        self.adPreferences = adPreferences
        self.bluetoothState = bleHID?.state ?? .idle
        self.usbCameraAuthorized = usbMonitor.cameraAuthorized
        let enabled = AdAutoAdvancePreferences.isEnabled(in: adPreferences)
        self.adAutoAdvanceEnabled = enabled
        self.adAutoAdvanceStatusText = enabled ? "已开启 · 等待红果短剧 AirPlay 投屏" : "未开启"

        if let bleHID {
            bleHID.onStateChanged = { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.bluetoothState = state
                }
            }
            remoteControlHandler = { _, action in
                bleHID.send(action)
            }
        }

        usbMonitor.$devices
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncUSBSessions()
                }
            }
            .store(in: &cancellables)

        usbMonitor.$cameraAuthorized
            .sink { [weak self] authorized in
                Task { @MainActor [weak self] in
                    self?.usbCameraAuthorized = authorized
                }
            }
            .store(in: &cancellables)

        syncUSBSessions()

        // Stop UxPlay helper processes if the app terminates via ⌘Q or logout,
        // where SwiftUI's onDisappear may not run.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.manager?.terminateAllProcessesForExit(waitUpTo: 1.0)
                self?.shutdown()
            }
        }
    }

    /// Must be called before slots are started so the manager forwards bridge
    /// messages and phase changes to this coordinator.
    public func attach(to manager: AirPlaySlotManager) {
        self.manager = manager
        manager.onBridgeMessage = { [weak self] slotID, message in
            Task { @MainActor [weak self] in
                self?.receive(slotID: slotID, message: message)
            }
        }
        manager.onSlotPhaseChanged = { [weak self] slotID, phase in
            Task { @MainActor [weak self] in
                self?.handleManagerPhase(slotID: slotID, phase: phase)
            }
        }
    }

    public func startBluetooth() {
        bleHID?.start()
    }

    public func volume(for slotID: Int) -> Float {
        volumes[slotID] ?? AudioPCMPlayer.defaultVolume
    }

    public func setVolume(_ value: Float, for slotID: Int) {
        let clamped = min(1, max(0, value))
        volumes[slotID] = clamped
        session(for: slotID).setVolume(clamped)
        windows[slotID]?.updateVolume(clamped)
    }

    public func performRemoteAction(_ action: RemoteControlAction, for slotID: Int) -> Bool {
        remoteControlHandler?(slotID, action) ?? false
    }

    /// Forwards pointer/keyboard input captured by any mirror window to the
    /// shared BLE HID peripheral. The slot identifier is intentionally unused:
    /// one HID peripheral controls the single paired iPhone.
    public func performInput(_ input: MirrorWindowInput) -> Bool {
        noteAdAutoAdvanceUserInteraction()
        guard let bleHID else { return false }
        switch input {
        case let .pointer(report):
            return bleHID.sendPointer(report)
        case let .keyboard(stroke):
            return bleHID.sendKeyboardStroke(stroke)
        }
    }

    // MARK: - Short-drama ad auto-advance (opt-in)

    public func setAdAutoAdvanceEnabled(_ enabled: Bool) {
        AdAutoAdvancePreferences.setEnabled(enabled, in: adPreferences)
        if enabled {
            adAutoAdvanceEnabled = true
            adDetector.reset()
            adAutoAdvancePhase = .idle
            adAutoAdvanceStatusText = adAutoAdvanceRequirementStatus()
        } else {
            adAutoAdvanceEnabled = false
            cancelAdAutoSwipe(releasePointer: true)
            invalidateAdAnalysis()
            adDetector.reset()
            adAutoAdvancePhase = .idle
            adAutoAdvanceStatusText = "未开启"
        }
    }

    /// Sends one manual upward swipe so the user can verify that AssistiveTouch
    /// drag actually pages 红果短剧 on their iPhone.
    @discardableResult
    public func testAdAutoSwipe() -> Bool {
        guard adAutoAdvanceEnabled else {
            adAutoAdvanceStatusText = "请先在设置中开启广告自动上滑"
            return false
        }
        guard adAutoSwipeTask == nil else { return false }
        guard bleHID?.state == .ready else {
            adAutoAdvanceStatusText = "蓝牙 HID 未连接，无法测试上滑"
            return false
        }
        adDetector.reset()
        adAutoAdvancePhase = .idle
        startAdAutoSwipe(reason: .manualTest)
        return adAutoSwipeTask != nil
    }

    private func adAutoAdvanceRequirementStatus() -> String {
        guard adAutoAdvanceEnabled else { return "未开启" }
        let streaming = sessions.values.filter { $0.phase == .streaming }.count
        if streaming > 1 {
            return "已开启 · 检测到多路 AirPlay，仅单路投屏时生效"
        }
        if streaming == 0 {
            return "已开启 · 等待红果短剧 AirPlay 投屏"
        }
        if bleHID?.state != .ready {
            return "已开启 · 等待蓝牙 HID 连接"
        }
        return "已开启 · 等待红果短剧广告读秒"
    }

    /// The slot whose frames may drive the shared BLE HID peripheral. With
    /// multiple streaming phones we cannot know which one is paired over BLE,
    /// so detection pauses instead of risking a swipe on the wrong phone.
    private var adActiveStreamingSlotID: Int? {
        let streaming = sessions.filter { $0.value.phase == .streaming }.map(\.key)
        return streaming.count == 1 ? streaming[0] : nil
    }

    private func adStreamingStateChanged() {
        guard adAutoAdvanceEnabled, adAutoSwipeTask == nil else { return }
        if adActiveStreamingSlotID == nil {
            invalidateAdAnalysis()
            adDetector.reset()
            adAutoAdvancePhase = .idle
            adAutoAdvanceStatusText = adAutoAdvanceRequirementStatus()
        } else if adAutoAdvancePhase == .idle {
            adAutoAdvanceStatusText = adAutoAdvanceRequirementStatus()
        }
    }

    func handleAdAutoAdvanceFrame(_ pixelBuffer: CVPixelBuffer, slotID: Int) {
        guard adAutoAdvanceEnabled, adAutoSwipeTask == nil, !adOCRInFlight else { return }
        guard adActiveStreamingSlotID == slotID else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - adLastAnalysisTime >= adSampleInterval else { return }
        adLastAnalysisTime = now
        adOCRInFlight = true
        let generation = adAnalysisGeneration
        let recognizer = adTextRecognizer
        let frame = AdAnalysisPixelBuffer(value: pixelBuffer)
        let queue = adOCRQueue
        queue.async { [weak self] in
            let texts = recognizer.recognizeText(in: frame.value)
            let finishedAt = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                self?.finishAdAutoAdvanceAnalysis(
                    texts: texts,
                    timestamp: finishedAt,
                    generation: generation
                )
            }
        }
    }

    private func finishAdAutoAdvanceAnalysis(
        texts: [AdRecognizedText],
        timestamp: TimeInterval,
        generation: Int
    ) {
        guard generation == adAnalysisGeneration else { return }
        adOCRInFlight = false
        guard adAutoAdvanceEnabled, adAutoSwipeTask == nil else { return }
        guard adActiveStreamingSlotID != nil else {
            adDetector.reset()
            adAutoAdvancePhase = .idle
            adAutoAdvanceStatusText = adAutoAdvanceRequirementStatus()
            return
        }
        let decision = adDetector.observe(AdFrameObservation(timestamp: timestamp, texts: texts))
        adAutoAdvancePhase = decision.phase
        if let status = decision.statusText {
            adAutoAdvanceStatusText = status
        }
        if decision.shouldAdvance {
            startAdAutoSwipe(reason: .adCountdownEnded)
        }
    }

    var hasActiveAdStreamingSlotForTesting: Bool { adActiveStreamingSlotID != nil }
    var adActiveStreamingSlotForTesting: Int? { adActiveStreamingSlotID }
    var adStreamingSlotCountForTesting: Int {
        sessions.values.filter { $0.phase == .streaming }.count
    }

    /// Test hook: run one OCR observation through the detector and swipe path.
    func handleAdObservationForTesting(_ observation: AdFrameObservation) {
        guard adAutoAdvanceEnabled, adAutoSwipeTask == nil,
              adActiveStreamingSlotID != nil
        else { return }
        let decision = adDetector.observe(observation)
        adAutoAdvancePhase = decision.phase
        if let status = decision.statusText {
            adAutoAdvanceStatusText = status
        }
        if decision.shouldAdvance {
            startAdAutoSwipe(reason: .adCountdownEnded)
        }
    }

    private func startAdAutoSwipe(reason: AdSwipeReason) {
        guard adAutoSwipeTask == nil else { return }
        guard let bleHID, bleHID.state == .ready else {
            adAutoAdvancePhase = .idle
            adAutoAdvanceStatusText = reason == .adCountdownEnded
                ? "检测到读秒结束，但蓝牙 HID 未连接，未自动上滑"
                : "蓝牙 HID 未连接，无法测试上滑"
            return
        }

        let plan = HIDAutoSwipeGesture.swipeUp()
        adSwipeLastPoint = NormalizedInputPoint(
            x: Double(plan.last?.report.x ?? 0) / Double(HIDPointerReport.axisMax),
            y: Double(plan.last?.report.y ?? 0) / Double(HIDPointerReport.axisMax)
        )
        adAutoAdvanceStatusText = reason == .adCountdownEnded
            ? "读秒结束，正在自动上滑…"
            : "正在测试自动上滑…"

        adAutoSwipeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var success = true
            for step in plan {
                if Task.isCancelled {
                    success = false
                    break
                }
                if step.delay > 0 {
                    let nanoseconds = UInt64(step.delay * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                }
                if Task.isCancelled {
                    success = false
                    break
                }
                guard self.bleHID?.state == .ready else {
                    success = false
                    break
                }
                self.adSwipeLastPoint = NormalizedInputPoint(
                    x: Double(step.report.x) / Double(HIDPointerReport.axisMax),
                    y: Double(step.report.y) / Double(HIDPointerReport.axisMax)
                )
                if !(self.bleHID?.sendPointer(step.report) ?? false) {
                    success = false
                    break
                }
            }
            if Task.isCancelled {
                if self.adAutoSwipeTask != nil {
                    self.adAutoSwipeTask = nil
                }
                return
            }
            if !success {
                self.releaseAdSwipePointer()
            }
            self.adAutoSwipeTask = nil

            switch reason {
            case .adCountdownEnded:
                if success {
                    self.adAutoAdvancePhase = .cooldown
                    self.adAutoAdvanceStatusText = "广告读秒结束，已自动上滑下一个"
                    if let slotID = self.adActiveStreamingSlotID {
                        self.windows[slotID]?.headerView.showTransientStatus(
                            "广告读秒结束，已自动上滑下一个",
                            duration: 3.0
                        )
                    }
                } else if self.adAutoAdvanceEnabled {
                    self.adAutoAdvanceStatusText = "自动上滑失败：蓝牙 HID 未就绪"
                    if let slotID = self.adActiveStreamingSlotID {
                        self.windows[slotID]?.headerView.showTransientStatus("自动上滑失败：蓝牙 HID 未就绪")
                    }
                }
            case .manualTest:
                self.adAutoAdvanceStatusText = success
                    ? "测试上滑已发送"
                    : "测试上滑失败：蓝牙 HID 未就绪"
            }
        }
    }

    private func cancelAdAutoSwipe(releasePointer: Bool) {
        guard let task = adAutoSwipeTask else { return }
        task.cancel()
        adAutoSwipeTask = nil
        if releasePointer {
            releaseAdSwipePointer()
        }
    }

    /// Safety release so an interrupted drag never leaves the left button held.
    private func releaseAdSwipePointer() {
        guard let bleHID, bleHID.state == .ready else { return }
        let point = adSwipeLastPoint
        _ = bleHID.sendPointer(
            HIDPointerReport(buttons: [], x: point.hidX, y: point.hidY)
        )
    }

    private func invalidateAdAnalysis() {
        adAnalysisGeneration &+= 1
        adOCRInFlight = false
    }

    private func noteAdAutoAdvanceUserInteraction() {
        guard adAutoAdvanceEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        adDetector.noteUserInteraction(at: now)
        if adAutoSwipeTask != nil {
            cancelAdAutoSwipe(releasePointer: true)
            adAutoAdvanceStatusText = "已取消自动上滑（检测到手动操作）"
        }
        if adAutoAdvancePhase != .idle {
            adAutoAdvancePhase = .idle
        }
    }

    public func restartBluetooth() {
        guard let bleHID else { return }
        bleHID.stop()
        bluetoothState = bleHID.state
        bleHID.start()
        bluetoothState = bleHID.state
    }

    /// Mirrors the manager's owned windows keyed by AirPlay slot.
    func windowController(forSlotID slotID: Int) -> MirrorVideoWindowController? {
        windows[slotID]
    }

    public func stopUSBMirror(id: String) {
        stopUSBSession(key: id)
    }

    /// Re-runs USB device discovery and retries any session that is not
    /// capturing (for example after the user grants Camera access or trusts
    /// the iPhone). USB mirroring is independent of AirPlay slots.
    public func rescanUSBMirroring() {
        let retryKeys = usbSessions
            .filter { $0.value.error != nil || !$0.value.controller.isCapturing }
            .map(\.key)
        for key in retryKeys {
            stopUSBSession(key: key)
        }
        usbMonitor.refresh()
        syncUSBSessions()
    }

    public var usbWindowCount: Int { usbSessions.count }

    public func removeSession(for slotID: Int) {
        sessions.removeValue(forKey: slotID)?.shutdown()
        resetDecodedFramePublishing(for: slotID)
        decodedFrames.removeValue(forKey: slotID)
        volumes.removeValue(forKey: slotID)
        closeWindow(slotID: slotID)
        recomputeSamePhoneWarnings()
        adStreamingStateChanged()
    }

    public func shutdown() {
        for task in decodedFramePublishTasks.values {
            task.cancel()
        }
        decodedFramePublishTasks.removeAll()
        decodedFramePublishTimes.removeAll()
        cancelAdAutoSwipe(releasePointer: true)
        invalidateAdAnalysis()
        adDetector.reset()
        adAutoAdvancePhase = .idle
        if adAutoAdvanceEnabled {
            adAutoAdvanceStatusText = "已开启 · 等待红果短剧 AirPlay 投屏"
        }
        for session in sessions.values {
            session.shutdown()
        }
        sessions.removeAll()
        for controller in windows.values {
            controller.onClosed = nil
            controller.close()
        }
        windows.removeAll()
        for key in Array(usbRetryTasks.keys) {
            usbRetryTasks.removeValue(forKey: key)?.cancel()
        }
        for key in Array(usbSessions.keys) {
            stopUSBSession(key: key)
        }
        bleHID?.stop()
        decodedFrames.removeAll()
        samePhoneWarnings = []
        usbDevices = []
    }

    // MARK: - AirPlay

    private func receive(slotID: Int, message: BridgeMessage) {
        session(for: slotID).handle(message)
    }

    private func handleManagerPhase(slotID: Int, phase: SlotPhase) {
        switch phase {
        case .idle, .stopped, .failed:
            sessions[slotID]?.shutdown()
            resetDecodedFramePublishing(for: slotID)
            decodedFrames[slotID] = 0
            closeWindow(slotID: slotID)
            recomputeSamePhoneWarnings()
            adStreamingStateChanged()
        case .starting, .advertising, .streaming:
            break
        }
    }

    /// Publishes the decoded-frame counter to SwiftUI at most twice per second.
    /// Updating a `@Published` property on every 60 fps frame re-evaluates the
    /// entire main window hierarchy every display cycle and keeps the main
    /// thread busy in SwiftUI layout even when no OCR is running.
    private func publishDecodedFrameCount(_ count: Int, for slotID: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let last = decodedFramePublishTimes[slotID] ?? 0
        if count == 0 || now - last >= 0.5 {
            decodedFramePublishTimes[slotID] = now
            decodedFramePublishTasks.removeValue(forKey: slotID)?.cancel()
            if decodedFrames[slotID] != count {
                decodedFrames[slotID] = count
            }
            return
        }
        // Coalesce intermediate frame counts and publish the latest value
        // shortly after the throttle window so tests/stats still converge.
        guard decodedFramePublishTasks[slotID] == nil else { return }
        decodedFramePublishTasks[slotID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.decodedFramePublishTasks.removeValue(forKey: slotID)
            guard let session = self.sessions[slotID] else { return }
            let latest = session.decodedFrames
            self.decodedFramePublishTimes[slotID] = ProcessInfo.processInfo.systemUptime
            if self.decodedFrames[slotID] != latest {
                self.decodedFrames[slotID] = latest
            }
        }
    }

    private func resetDecodedFramePublishing(for slotID: Int) {
        decodedFramePublishTasks.removeValue(forKey: slotID)?.cancel()
        decodedFramePublishTimes.removeValue(forKey: slotID)
    }

    private func session(for slotID: Int) -> AirPlaySlotSession {
        if let existing = sessions[slotID] {
            return existing
        }
        let session = AirPlaySlotSession(slotID: slotID, volume: volume(for: slotID))
        session.onDecodedFrame = { [weak self] pixelBuffer, _ in
            guard let self else { return }
            self.windows[slotID]?.present(pixelBuffer: pixelBuffer)
            self.handleAdAutoAdvanceFrame(pixelBuffer, slotID: slotID)
        }
        session.onVideoConfig = { [weak self] _ in
            guard let self else { return }
            self.ensureWindow(slotID: slotID)
            self.windows[slotID]?.show()
        }
        session.onClientIdentity = { [weak self] _, _ in
            self?.updateWindowTitle(slotID: slotID)
            self?.recomputeSamePhoneWarnings()
        }
        session.onPhaseChanged = { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .idle, .advertising, .stopped, .failed:
                self.closeWindow(slotID: slotID)
            case .starting, .streaming:
                break
            }
            self.recomputeSamePhoneWarnings()
            self.adStreamingStateChanged()
        }
        session.onFrameCountChanged = { [weak self] count in
            self?.publishDecodedFrameCount(count, for: slotID)
        }
        sessions[slotID] = session
        return session
    }

    private func ensureWindow(slotID: Int) {
        if let existing = windows[slotID] {
            existing.updateTitle(windowTitle(slotID: slotID))
            existing.updateVolume(volume(for: slotID))
            return
        }
        let slotName = manager?.slot(id: slotID)?.config.serviceName ?? "AirPlay \(slotID + 1)"
        let controller = MirrorVideoWindowController(
            title: windowTitle(slotID: slotID),
            initialVolume: volume(for: slotID),
            connection: .airPlay(serviceName: slotName),
            onVolumeChanged: { [weak self] value in
                self?.setVolume(value, for: slotID)
            },
            onRemoteAction: { [weak self] action in
                self?.performRemoteAction(action, for: slotID) ?? false
            },
            onInput: { [weak self] input in
                self?.performInput(input) ?? false
            }
        )
        controller.onClosed = { [weak self, weak controller] in
            guard let self, let controller else { return }
            if self.windows[slotID] === controller {
                self.windows.removeValue(forKey: slotID)
            }
        }
        windows[slotID] = controller
        if let warning = samePhoneWarnings.first(where: { $0.slotID == slotID }) {
            controller.updateWarning(warning.message)
        }
        NSApp?.activate(ignoringOtherApps: true)
    }

    private func updateWindowTitle(slotID: Int) {
        windows[slotID]?.updateTitle(windowTitle(slotID: slotID))
    }

    private func windowTitle(slotID: Int) -> String {
        let slotName = manager?.slot(id: slotID)?.config.serviceName ?? "AirPlay \(slotID + 1)"
        if let name = sessions[slotID]?.clientName, !name.isEmpty {
            return "\(slotName) — \(name)"
        }
        return slotName
    }

    private func closeWindow(slotID: Int) {
        guard let controller = windows.removeValue(forKey: slotID) else { return }
        controller.onClosed = nil
        controller.close()
    }

    private func recomputeSamePhoneWarnings() {
        let activeAirPlay: [AirPlayClientIdentity] = sessions.compactMap { slotID, session in
            guard session.phase == .streaming else { return nil }
            let name = session.clientName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let deviceID = session.clientDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty || !(deviceID ?? "").isEmpty else { return nil }
            return AirPlayClientIdentity(
                slotID: slotID,
                name: name.isEmpty ? (deviceID ?? "AirPlay") : name,
                deviceID: deviceID
            )
        }
        let activeUSB = usbSessions.values
            .filter { $0.controller.isCapturing }
            .map(\.identity)
        let warnings = SamePhoneWarningDetector.warnings(
            airPlaySessions: activeAirPlay,
            usbDevices: activeUSB
        )
        samePhoneWarnings = warnings
        for (slotID, controller) in windows {
            controller.updateWarning(warnings.first(where: { $0.slotID == slotID })?.message)
        }
        for (_, usbSession) in usbSessions {
            let matching = warnings.first { warning in
                DeviceIdentityMatcher.matches(
                    airPlay: DeviceIdentity(name: warning.airPlayName),
                    usb: usbSession.identity
                )
            }
            usbSession.window.updateWarning(matching?.message)
        }
    }

    // MARK: - USB

    private func syncUSBSessions() {
        var wanted: [String: DeviceIdentity] = [:]
        for device in usbMonitor.devices {
            let key = usbKey(for: device)
            if wanted[key] == nil {
                wanted[key] = device
            }
        }
        for key in Array(usbSessions.keys) where wanted[key] == nil {
            stopUSBSession(key: key)
        }
        for (key, identity) in wanted where usbSessions[key] == nil {
            startUSBSession(key: key, identity: identity)
        }
        refreshUSBDeviceStates()
    }

    private func usbKey(for device: DeviceIdentity) -> String {
        if let identifier = device.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !identifier.isEmpty
        {
            return identifier
        }
        return "name:\(DeviceIdentityMatcher.normalizeName(device.name))"
    }

    private func startUSBSession(key: String, identity: DeviceIdentity) {
        usbRetryTasks.removeValue(forKey: key)?.cancel()
        let audioPlayer = AudioPCMPlayer(volume: AudioPCMPlayer.defaultVolume)
        let window = MirrorVideoWindowController(
            title: "\(identity.name) — USB",
            initialVolume: audioPlayer.volume,
            connection: .usb(deviceName: identity.name),
            onVolumeChanged: { value in
                audioPlayer.setVolume(value)
            },
            onRemoteAction: { [weak self] action in
                self?.performRemoteAction(action, for: -1) ?? false
            },
            onInput: { [weak self] input in
                self?.performInput(input) ?? false
            }
        )
        let controller = usbCaptureFactory.makeController(for: identity)
        let managed = USBManagedSession(
            key: key,
            identity: identity,
            controller: controller,
            audioPlayer: audioPlayer,
            window: window
        )
        usbSessions[key] = managed

        controller.events = USBCaptureEvents(
            onVideoFrame: { [weak self] pixelBuffer, _ in
                let box = SendableUSBFrame(value: pixelBuffer)
                Task { @MainActor [weak self] in
                    guard let self, let session = self.usbSessions[key] else { return }
                    session.window.present(pixelBuffer: box.value)
                    session.frameCount += 1
                    // Avoid publishing UI state on every 60 fps frame; keep
                    // the first frame immediate and otherwise update ~4 Hz.
                    if session.frameCount == 1 || session.frameCount % 15 == 0 {
                        self.refreshUSBDeviceStates()
                    }
                }
            },
            onAudioPCM: { [weak self] sample in
                let value = sample
                Task { @MainActor [weak self] in
                    guard let self, let session = self.usbSessions[key] else { return }
                    if session.lastAudioFormat != value.format {
                        session.lastAudioFormat = value.format
                        session.audioPlayer.configure(
                            sampleRate: UInt32(value.format.sampleRate.rounded()),
                            channels: value.format.channels,
                            bitsPerSample: value.format.bitsPerSample
                        )
                    }
                    session.audioPlayer.enqueue(pcm: value.data, presentationTime: value.presentationTime)
                    session.audioBufferCount += 1
                    if session.audioBufferCount == 1 || session.audioBufferCount % 15 == 0 {
                        self.refreshUSBDeviceStates()
                    }
                }
            },
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, let session = self.usbSessions[key] else { return }
                    session.error = message
                    session.window.updateWaitingHint(message)
                    self.refreshUSBDeviceStates()
                    // Audio-format warnings can arrive while video keeps
                    // running; only retry when capture actually failed.
                    if !session.controller.isCapturing {
                        self.scheduleUSBAutoRetry(key: key)
                    }
                }
            },
            onCaptureStateChanged: { [weak self] capturing in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if capturing, let session = self.usbSessions[key] {
                        session.error = nil
                        session.window.updateWaitingHint(nil)
                    }
                    self.refreshUSBDeviceStates()
                    self.recomputeSamePhoneWarnings()
                }
            }
        )
        window.onClosed = { [weak self] in
            self?.stopUSBSession(key: key)
        }

        do {
            try controller.start()
            window.show()
        } catch {
            managed.error = error.localizedDescription
            window.updateWaitingHint(error.localizedDescription)
            scheduleUSBAutoRetry(key: key)
        }
        refreshUSBDeviceStates()
        recomputeSamePhoneWarnings()
    }

    /// Retries the same failed USB mirror session in place (keeping its
    /// window) while the iPhone is still locked/untrusted or while capture is
    /// starting up. User-initiated stop/close cancels the retry.
    private func scheduleUSBAutoRetry(key: String) {
        guard usbRetryTasks[key] == nil, usbSessions[key] != nil else { return }
        let delay = max(0.05, usbAutoRetryDelay)
        usbRetryTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.usbRetryTasks.removeValue(forKey: key)
            guard let session = self.usbSessions[key], session.error != nil else { return }
            session.error = nil
            do {
                try session.controller.start()
            } catch {
                session.error = error.localizedDescription
                self.refreshUSBDeviceStates()
                self.scheduleUSBAutoRetry(key: key)
                return
            }
            self.refreshUSBDeviceStates()
            self.recomputeSamePhoneWarnings()
        }
    }

    private func stopUSBSession(key: String) {
        usbRetryTasks.removeValue(forKey: key)?.cancel()
        guard let session = usbSessions.removeValue(forKey: key) else { return }
        session.controller.events = USBCaptureEvents()
        session.controller.stop()
        session.audioPlayer.stop()
        session.window.onClosed = nil
        session.window.close()
        refreshUSBDeviceStates()
        recomputeSamePhoneWarnings()
    }

    private func refreshUSBDeviceStates() {
        usbDevices = usbSessions.map { key, session in
            USBMirrorDevice(
                id: key,
                identity: session.identity,
                isCapturing: session.controller.isCapturing,
                frameCount: session.frameCount,
                audioBufferCount: session.audioBufferCount,
                error: session.error
            )
        }
        .sorted { $0.identity.name < $1.identity.name }
    }
}

private struct AdAnalysisPixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
}
