import CoreVideo
import Foundation
import Testing
@testable import CastDockCore
@testable import CastDockUI

// MARK: - Test doubles

final class FakeAdTextRecognizer: AdTextRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var callCountStorage = 0
    private var queuedResults: [[AdRecognizedText]] = []

    init(results: [[AdRecognizedText]] = []) {
        queuedResults = results
    }

    func recognizeText(in pixelBuffer: CVPixelBuffer) -> [AdRecognizedText] {
        lock.lock()
        callCountStorage += 1
        let result = queuedResults.isEmpty ? [] : queuedResults.removeFirst()
        lock.unlock()
        return result
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCountStorage
    }
}

private func makeDefaults() -> UserDefaults {
    let suite = "com.castdock.tests.ad.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

private func observation(_ timestamp: TimeInterval, _ texts: [String]) -> AdFrameObservation {
    AdFrameObservation(
        timestamp: timestamp,
        texts: texts.map { AdRecognizedText(text: $0) }
    )
}

// MARK: - Parser

struct AdTextParserTests {
    @Test func extractsCountdownFormats() {
        #expect(AdTextParser.countdown(in: "5s") == AdTextParser.CountdownToken(value: 5, isExplicit: true))
        #expect(AdTextParser.countdown(in: "10秒") == AdTextParser.CountdownToken(value: 10, isExplicit: true))
        #expect(AdTextParser.countdown(in: "跳过 5s") == AdTextParser.CountdownToken(value: 5, isExplicit: true))
        #expect(AdTextParser.countdown(in: "5s 跳过")?.value == 5)
        #expect(AdTextParser.countdown(in: "广告 5s")?.value == 5)
        #expect(AdTextParser.countdown(in: "５ｓ")?.value == 5)
        #expect(AdTextParser.countdown(in: "0s")?.value == 0)
        #expect(AdTextParser.countdown(in: "5") == AdTextParser.CountdownToken(value: 5, isExplicit: false))

        #expect(AdTextParser.countdown(in: "跳过") == nil)
        #expect(AdTextParser.countdown(in: "第5集") == nil)
        #expect(AdTextParser.countdown(in: "2024") == nil)
        #expect(AdTextParser.countdown(in: "5.5") == nil)
        #expect(AdTextParser.countdown(in: "16s") == nil)
        #expect(AdTextParser.countdown(in: "abc") == nil)
    }

    @Test func recognizesMarkersAndKeywords() {
        let profile = AdAutoAdvanceProfile.hongguoShortDrama
        #expect(AdTextParser.isAdMarker("广告", profile: profile))
        #expect(AdTextParser.isAdMarker("广告 5s", profile: profile))
        #expect(AdTextParser.isAdMarker("赞助", profile: profile))
        #expect(!AdTextParser.isAdMarker("这是一段很长的视频字幕里提到了广告两个字", profile: profile))
        #expect(AdTextParser.containsKeyword("跳过广告", keywords: profile.skipKeywords))
        #expect(AdTextParser.containsKeyword("立即下载", keywords: profile.ctaKeywords))
        #expect(!AdTextParser.containsKeyword("普通字幕", keywords: profile.ctaKeywords))
    }
}

// MARK: - Detector state machine

struct AdAutoAdvanceDetectorTests {
    @Test func firesOnceAfterCountdownEndsWhileAdRemains() {
        var detector = AdAutoAdvanceDetector()
        let timeline: [(TimeInterval, [String])] = [
            (0.0, ["广告", "5s"]),
            (0.5, ["广告", "4s"]),
            (1.0, ["广告", "3s"]),
            (1.5, ["广告", "2s"]),
            (2.0, ["广告", "1s"]),
            (2.5, ["广告"]),
            (3.0, ["广告"]),
            (3.5, ["广告"]),
            (4.0, ["广告"]),
        ]
        var decisions: [AdAutoAdvanceDecision] = []
        for (timestamp, texts) in timeline {
            decisions.append(detector.observe(observation(timestamp, texts)))
        }

        #expect(decisions[0].phase == .adCountdown(5))
        #expect(decisions[1].phase == .adCountdown(4))
        #expect(decisions[4].phase == .adCountdown(1))
        #expect(decisions[5].shouldAdvance == false)
        #expect(decisions[6].shouldAdvance == false)
        #expect(decisions[7].phase == .adEnding)
        #expect(decisions[7].shouldAdvance == false)
        #expect(decisions[8].phase == .cooldown)
        #expect(decisions[8].shouldAdvance == true)
        #expect(decisions.filter(\.shouldAdvance).count == 1)

        // During cooldown the same ad overlay must not trigger a second swipe.
        #expect(detector.observe(observation(4.5, ["广告"])).shouldAdvance == false)
        #expect(detector.observe(observation(5.0, ["广告"])).shouldAdvance == false)
        // After cooldown the ad is still there without a new countdown: no swipe.
        #expect(detector.observe(observation(7.5, ["广告"])).shouldAdvance == false)
        #expect(detector.observe(observation(8.0, ["广告"])).shouldAdvance == false)
        #expect(detector.observe(observation(10.0, ["广告"])).shouldAdvance == false)
    }

    @Test func doesNotSwipeWhenAdAutoAdvancesItself() {
        var detector = AdAutoAdvanceDetector()
        let timeline: [(TimeInterval, [String])] = [
            (0.0, ["广告", "2s"]),
            (0.5, ["广告", "1s"]),
            (1.0, ["新视频标题", "正常内容"]),
            (1.5, ["新视频标题", "正常内容"]),
            (2.0, ["新视频标题", "正常内容"]),
            (3.0, ["广告"]), // marker alone later must not trigger without countdown
        ]
        var sawAdvance = false
        for (timestamp, texts) in timeline {
            let decision = detector.observe(observation(timestamp, texts))
            sawAdvance = sawAdvance || decision.shouldAdvance
        }
        #expect(!sawAdvance)
    }

    @Test func ignoresNormalVideoNumbersAndShortMarkerSubtitle() {
        var detector = AdAutoAdvanceDetector()
        // Pure numbers without ad context are ignored.
        for (timestamp, texts) in [
            (0.0, ["今日推荐", "5"]),
            (0.5, ["今日推荐", "4"]),
            (1.0, ["今日推荐", "3"]),
            (1.5, ["今日推荐", "2"]),
        ] {
            let decision = detector.observe(observation(timestamp, texts))
            #expect(decision.phase == .idle)
            #expect(!decision.shouldAdvance)
        }

        // A subtitle mentioning "广告" without a countdown never fires.
        var secondDetector = AdAutoAdvanceDetector()
        for (timestamp, texts) in [
            (0.0, ["今天聊聊广告", "3个技巧"]),
            (0.5, ["今天聊聊广告", "3个技巧"]),
            (1.0, ["普通字幕", "下一页"]),
            (2.5, ["普通字幕", "下一页"]),
        ] {
            #expect(!secondDetector.observe(observation(timestamp, texts)).shouldAdvance)
        }
    }

    @Test func countdownReappearingAfterOCRMissDoesNotFireEarly() {
        var detector = AdAutoAdvanceDetector()
        let timeline: [(TimeInterval, [String])] = [
            (0.0, ["广告", "3s"]),
            (0.5, ["广告", "2s"]),
            (1.0, ["广告"]),
            (1.5, ["广告"]),
            (2.0, ["广告", "1s"]),
            (2.5, ["广告"]),
            (3.0, ["广告"]),
            (3.5, ["广告"]),
            (4.0, ["广告"]),
        ]
        var advances: [TimeInterval] = []
        for (timestamp, texts) in timeline {
            let decision = detector.observe(observation(timestamp, texts))
            if decision.shouldAdvance {
                advances.append(timestamp)
            }
        }
        #expect(advances == [4.0])
    }

    @Test func userInteractionCancelsTrackingAndSuppressesDetection() {
        var detector = AdAutoAdvanceDetector()
        #expect(detector.observe(observation(0.0, ["广告", "3s"])).phase == .adCountdown(3))
        #expect(detector.observe(observation(0.5, ["广告", "2s"])).phase == .adCountdown(2))
        detector.noteUserInteraction(at: 0.6)

        // Suppressed window: residual ad frames are ignored.
        #expect(detector.observe(observation(1.0, ["广告", "1s"])).phase == .idle)
        #expect(detector.observe(observation(1.5, ["广告"])).phase == .idle)
        // Suppression over, but without a fresh countdown nothing fires.
        #expect(detector.observe(observation(2.2, ["广告"])).phase == .adCountdown(nil))
        #expect(detector.observe(observation(2.7, ["广告"])).phase == .adCountdown(nil))
        #expect(detector.observe(observation(4.5, ["广告"])).shouldAdvance == false)
    }

    @Test func userInteractionDuringEndingPreventsSwipe() {
        var detector = AdAutoAdvanceDetector()
        for (timestamp, texts) in [
            (0.0, ["广告", "2s"]),
            (0.5, ["广告", "1s"]),
            (1.0, ["广告"]),
            (1.5, ["广告"]),
            (2.0, ["广告"]),
        ] {
            let decision = detector.observe(observation(timestamp, texts))
            if timestamp == 2.0 {
                #expect(decision.phase == .adEnding)
            }
        }
        detector.noteUserInteraction(at: 2.1)
        let after = detector.observe(observation(2.5, ["广告"]))
        #expect(after.phase == .idle)
        #expect(!after.shouldAdvance)
    }

    @Test func nextAdWithCountdownFiresAgainAfterCooldown() {
        var detector = AdAutoAdvanceDetector()
        var advanceTimes: [TimeInterval] = []
        let timeline: [(TimeInterval, [String])] = [
            (0.0, ["广告", "2s"]),
            (0.5, ["广告", "1s"]),
            (1.0, ["广告"]),
            (1.5, ["广告"]),
            (2.0, ["广告"]),
            (2.5, ["广告"]),
            (3.0, ["广告"]),
            (3.5, ["广告"]),
            (4.0, ["广告"]),
            (12.0, ["广告", "2s"]),
            (12.5, ["广告", "1s"]),
            (13.0, ["广告"]),
            (13.5, ["广告"]),
            (14.0, ["广告"]),
            (14.5, ["广告"]),
        ]
        for (timestamp, texts) in timeline {
            let decision = detector.observe(observation(timestamp, texts))
            if decision.shouldAdvance {
                advanceTimes.append(timestamp)
            }
        }
        #expect(advanceTimes == [2.5, 14.5])
    }

    @Test func plainNumericCountdownWithAdContextRequiresRepeatedSamples() {
        var detector = AdAutoAdvanceDetector()
        let timeline: [(TimeInterval, [String])] = [
            (0.0, ["广告", "5"]),
            (0.5, ["广告", "4"]),
            (1.0, ["广告", "3"]),
            (1.5, ["广告"]),
            (2.0, ["广告"]),
            (2.5, ["广告"]),
            (3.0, ["广告"]),
        ]
        var advance = false
        for (timestamp, texts) in timeline {
            advance = advance || detector.observe(observation(timestamp, texts)).shouldAdvance
        }
        #expect(advance)
    }
}

// MARK: - Swipe gesture / preferences

struct HIDAutoSwipeGestureTests {
    @Test func swipePlanUsesUpwardDragWithMatchingPressAndRelease() {
        let steps = HIDAutoSwipeGesture.swipeUp()
        #expect(steps.count == 11)
        #expect(steps[0].delay == 0)
        #expect(steps[0].report.buttons == [])
        #expect(steps[1].delay > 0)
        #expect(steps[1].report.buttons == [.left])
        #expect(steps[1].report.x == steps[0].report.x)
        #expect(steps[1].report.y == steps[0].report.y)

        for index in 2 ... 9 {
            #expect(steps[index].report.buttons == [.left])
            #expect(steps[index].delay > 0)
            #expect(steps[index].report.y < steps[index - 1].report.y)
            #expect(steps[index].report.x == steps[0].report.x)
        }

        #expect(steps[10].report.buttons == [])
        #expect(steps[10].delay > 0)
        #expect(steps[10].report.y == NormalizedInputPoint(x: 0.5, y: 0.24).hidY)
        #expect(steps[10].report.y == steps[9].report.y)

        let total = steps.reduce(0) { $0 + $1.delay }
        #expect(total > 0.25 && total < 0.5)
        #expect(HIDAutoSwipeGesture.swipeUpTotalDuration == total)
    }
}

struct AdAutoAdvancePreferencesTests {
    @Test func defaultsToOffAndPersists() {
        let defaults = makeDefaults()
        #expect(!AdAutoAdvancePreferences.isEnabled(in: defaults))
        AdAutoAdvancePreferences.setEnabled(true, in: defaults)
        #expect(AdAutoAdvancePreferences.isEnabled(in: defaults))
        AdAutoAdvancePreferences.setEnabled(false, in: defaults)
        #expect(!AdAutoAdvancePreferences.isEnabled(in: defaults))
    }
}

// MARK: - Coordinator integration

@MainActor
struct AdAutoAdvanceCoordinatorTests {
    private func makeCoordinator(
        ble: FakeBLEHID,
        recognizer: FakeAdTextRecognizer = FakeAdTextRecognizer(),
        defaults: UserDefaults
    ) -> AirPlaySessionCoordinator {
        AirPlaySessionCoordinator(
            usbMonitor: USBDeviceMonitor(discovery: M4USBDiscovery(devices: [])),
            usbCaptureFactory: FakeUSBCaptureFactory(),
            bleHID: ble,
            adTextRecognizer: recognizer,
            adPreferences: defaults
        )
    }

    private func makeStreamingManager(slotCount: Int = 1) -> AirPlaySlotManager {
        let manager = AirPlaySlotManager(
            initialSlotCount: slotCount,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-ad-auto-tests")
        )
        return manager
    }

    private func waitForSwipe(ble: FakeBLEHID, expectedCount: Int) async throws {
        let plan = HIDAutoSwipeGesture.swipeUp()
        for _ in 0 ..< 150 where ble.pointerReports.count < expectedCount {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        _ = plan
    }

    @Test func switchDefaultsOffPersistsAndGatesAutoSwipe() async throws {
        let defaults = makeDefaults()
        let ble = FakeBLEHID()
        ble.state = .ready
        let coordinator = makeCoordinator(ble: ble, defaults: defaults)
        let manager = makeStreamingManager(slotCount: 1)
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        for _ in 0 ..< 50 where !coordinator.hasActiveAdStreamingSlotForTesting {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.hasActiveAdStreamingSlotForTesting)
        #expect(!coordinator.adAutoAdvanceEnabled)
        #expect(coordinator.adAutoAdvanceStatusText == "未开启")

        // Disabled: ad observations do nothing.
        let base = ProcessInfo.processInfo.systemUptime
        for (offset, texts) in [(0.0, ["广告", "2s"]), (0.5, ["广告", "1s"]), (1.0, ["广告"]), (1.5, ["广告"]), (2.0, ["广告"]), (2.5, ["广告"])] {
            coordinator.handleAdObservationForTesting(observation(base + offset, texts))
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(ble.pointerReports.isEmpty)
        #expect(coordinator.adAutoAdvancePhase == .idle)

        // Enable via the persisted switch.
        coordinator.setAdAutoAdvanceEnabled(true)
        #expect(coordinator.adAutoAdvanceEnabled)
        #expect(AdAutoAdvancePreferences.isEnabled(in: defaults))
        #expect(ble.pointerReports.isEmpty)

        let base2 = ProcessInfo.processInfo.systemUptime + 10
        for (offset, texts) in [(0.0, ["广告", "2s"]), (0.5, ["广告", "1s"]), (1.0, ["广告"]), (1.5, ["广告"]), (2.0, ["广告"]), (2.5, ["广告"])] {
            coordinator.handleAdObservationForTesting(observation(base2 + offset, texts))
        }
        let expected = HIDAutoSwipeGesture.swipeUp().map(\.report)
        try await waitForSwipe(ble: ble, expectedCount: expected.count)
        #expect(ble.pointerReports == expected)
        #expect(coordinator.adAutoAdvanceStatusText.contains("已自动上滑"))
        #expect(coordinator.adAutoAdvancePhase == .cooldown)

        // Additional ad frames during cooldown must not produce another swipe.
        coordinator.handleAdObservationForTesting(observation(base2 + 3.0, ["广告"]))
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(ble.pointerReports.count == expected.count)

        // Persisted preference survives a fresh coordinator; default is still off.
        let reopened = makeCoordinator(ble: ble, defaults: defaults)
        #expect(reopened.adAutoAdvanceEnabled)

        coordinator.setAdAutoAdvanceEnabled(false)
        #expect(!AdAutoAdvancePreferences.isEnabled(in: defaults))
        #expect(coordinator.adAutoAdvanceStatusText == "未开启")
        coordinator.shutdown()
        reopened.shutdown()
    }

    @Test func multipleStreamingSlotsPauseAutoAdvance() async throws {
        let defaults = makeDefaults()
        let ble = FakeBLEHID()
        ble.state = .ready
        let coordinator = makeCoordinator(ble: ble, defaults: defaults)
        let manager = makeStreamingManager(slotCount: 2)
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        manager.onBridgeMessage?(1, .state(phase: .streaming, detail: "Mirroring"))
        for _ in 0 ..< 50 where coordinator.adStreamingSlotCountForTesting != 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.adStreamingSlotCountForTesting == 2)
        #expect(coordinator.adActiveStreamingSlotForTesting == nil)

        coordinator.setAdAutoAdvanceEnabled(true)
        #expect(coordinator.adAutoAdvanceStatusText.contains("多路 AirPlay"))

        let base = ProcessInfo.processInfo.systemUptime + 20
        for (offset, texts) in [(0.0, ["广告", "2s"]), (0.5, ["广告", "1s"]), (1.0, ["广告"]), (1.5, ["广告"]), (2.0, ["广告"]), (2.5, ["广告"])] {
            coordinator.handleAdObservationForTesting(observation(base + offset, texts))
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(ble.pointerReports.isEmpty)

        coordinator.shutdown()
    }

    @Test func manualTestSwipeUsesSwipePlanOnlyWhenEnabledAndBluetoothReady() async throws {
        let defaults = makeDefaults()
        let ble = FakeBLEHID()
        ble.state = .advertising
        let coordinator = makeCoordinator(ble: ble, defaults: defaults)

        #expect(!coordinator.testAdAutoSwipe())
        #expect(coordinator.adAutoAdvanceStatusText.contains("先在设置中开启"))

        coordinator.setAdAutoAdvanceEnabled(true)
        #expect(!coordinator.testAdAutoSwipe())
        #expect(coordinator.adAutoAdvanceStatusText.contains("蓝牙 HID 未连接"))

        ble.state = .ready
        #expect(coordinator.testAdAutoSwipe())
        let expected = HIDAutoSwipeGesture.swipeUp().map(\.report)
        try await waitForSwipe(ble: ble, expectedCount: expected.count)
        #expect(ble.pointerReports == expected)
        #expect(coordinator.adAutoAdvanceStatusText == "测试上滑已发送")
        coordinator.shutdown()
    }

    @Test func airPlayDecodedFramesTriggerOCRWhenEnabledAndSingleSlot() async throws {
        let defaults = makeDefaults()
        let ble = FakeBLEHID()
        ble.state = .ready
        let recognizer = FakeAdTextRecognizer()
        let coordinator = makeCoordinator(ble: ble, recognizer: recognizer, defaults: defaults)
        let manager = makeStreamingManager(slotCount: 1)
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        for _ in 0 ..< 50 where !coordinator.hasActiveAdStreamingSlotForTesting {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let buffer = try #require(SyntheticVideoFactory.makeBGRA(width: 64, height: 32))

        // Disabled: frames are not analyzed.
        coordinator.handleAdAutoAdvanceFrame(buffer, slotID: 0)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(recognizer.callCount == 0)

        coordinator.setAdAutoAdvanceEnabled(true)
        coordinator.handleAdAutoAdvanceFrame(buffer, slotID: 0)
        for _ in 0 ..< 100 where recognizer.callCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(recognizer.callCount == 1)

        // Same sample interval: throttled.
        coordinator.handleAdAutoAdvanceFrame(buffer, slotID: 0)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(recognizer.callCount == 1)

        // Wrong slot is ignored.
        coordinator.handleAdAutoAdvanceFrame(buffer, slotID: 1)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(recognizer.callCount == 1)

        // After the sample interval another frame is analyzed.
        try await Task.sleep(nanoseconds: 550_000_000)
        coordinator.handleAdAutoAdvanceFrame(buffer, slotID: 0)
        for _ in 0 ..< 100 where recognizer.callCount < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(recognizer.callCount == 2)
        coordinator.shutdown()
    }

    @Test func manualInputCancelsInFlightAutoSwipeAndReleasesPointer() async throws {
        let defaults = makeDefaults()
        let ble = FakeBLEHID()
        ble.state = .ready
        let coordinator = makeCoordinator(ble: ble, defaults: defaults)
        let manager = makeStreamingManager(slotCount: 1)
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        for _ in 0 ..< 50 where !coordinator.hasActiveAdStreamingSlotForTesting {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        coordinator.setAdAutoAdvanceEnabled(true)

        let base = ProcessInfo.processInfo.systemUptime + 30
        for (offset, texts) in [(0.0, ["广告", "2s"]), (0.5, ["广告", "1s"]), (1.0, ["广告"]), (1.5, ["广告"]), (2.0, ["广告"]), (2.5, ["广告"])] {
            coordinator.handleAdObservationForTesting(observation(base + offset, texts))
        }
        // The swipe starts immediately on the trigger observation; interrupt
        // it with a manual input while reports are still being sent.
        #expect(coordinator.performInput(.pointer(HIDPointerReport(x: 100, y: 200))))
        #expect(coordinator.adAutoAdvanceStatusText.contains("已取消自动上滑"))
        try await Task.sleep(nanoseconds: 500_000_000)

        let reports = ble.pointerReports
        #expect(!reports.isEmpty)
        #expect(reports.last?.buttons == [])
        let planCount = HIDAutoSwipeGesture.swipeUp().count
        #expect(reports.count < planCount)
        coordinator.shutdown()
    }
}
