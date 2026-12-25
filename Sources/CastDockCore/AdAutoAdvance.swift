import Foundation

/// One piece of text returned by OCR for a sampled AirPlay frame. Coordinates
/// are normalized to the frame (0...1, origin top-left) and the text is the
/// candidate's raw string.
public struct AdRecognizedText: Equatable, Sendable {
    public let text: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let confidence: Float

    public init(
        text: String,
        x: Double = 0,
        y: Double = 0,
        width: Double = 0,
        height: Double = 0,
        confidence: Float = 1
    ) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.confidence = confidence
    }
}

public struct AdFrameObservation: Equatable, Sendable {
    public let timestamp: TimeInterval
    public let texts: [AdRecognizedText]

    public init(timestamp: TimeInterval, texts: [AdRecognizedText]) {
        self.timestamp = timestamp
        self.texts = texts
    }
}

public enum AdAutoAdvancePhase: Equatable, Sendable {
    case idle
    case adCountdown(Int?)
    case adEnding
    case cooldown

    public var statusText: String? {
        switch self {
        case .idle:
            nil
        case let .adCountdown(remaining):
            if let remaining {
                "检测到广告 · 读秒 \(remaining)s"
            } else {
                "检测到广告"
            }
        case .adEnding:
            "读秒结束，准备上滑"
        case .cooldown:
            nil
        }
    }
}

public struct AdAutoAdvanceDecision: Equatable, Sendable {
    public let phase: AdAutoAdvancePhase
    public let shouldAdvance: Bool
    public let statusText: String?

    public init(phase: AdAutoAdvancePhase, shouldAdvance: Bool, statusText: String?) {
        self.phase = phase
        self.shouldAdvance = shouldAdvance
        self.statusText = statusText
    }
}

/// Tunable heuristics for short-drama feed ads. The profile is intentionally
/// data-only so additional apps can be supported without touching the state
/// machine.
public struct AdAutoAdvanceProfile: Equatable, Sendable {
    public var adMarkerKeywords: [String]
    public var ctaKeywords: [String]
    public var skipKeywords: [String]
    public var maxMarkerLength: Int
    public var countdownRange: ClosedRange<Int>
    public var confirmationSamples: Int
    public var countdownGoneGrace: TimeInterval
    public var postCountdownDelay: TimeInterval
    public var signalLossTimeout: TimeInterval
    public var maxTrackingDuration: TimeInterval
    public var cooldownDuration: TimeInterval
    public var userInteractionSuppression: TimeInterval

    public init(
        adMarkerKeywords: [String],
        ctaKeywords: [String],
        skipKeywords: [String],
        maxMarkerLength: Int,
        countdownRange: ClosedRange<Int>,
        confirmationSamples: Int,
        countdownGoneGrace: TimeInterval,
        postCountdownDelay: TimeInterval,
        signalLossTimeout: TimeInterval,
        maxTrackingDuration: TimeInterval,
        cooldownDuration: TimeInterval,
        userInteractionSuppression: TimeInterval
    ) {
        self.adMarkerKeywords = adMarkerKeywords
        self.ctaKeywords = ctaKeywords
        self.skipKeywords = skipKeywords
        self.maxMarkerLength = maxMarkerLength
        self.countdownRange = countdownRange
        self.confirmationSamples = confirmationSamples
        self.countdownGoneGrace = countdownGoneGrace
        self.postCountdownDelay = postCountdownDelay
        self.signalLossTimeout = signalLossTimeout
        self.maxTrackingDuration = maxTrackingDuration
        self.cooldownDuration = cooldownDuration
        self.userInteractionSuppression = userInteractionSuppression
    }

    /// Heuristics for 红果短剧 (feed ads with an "广告" badge and a short
    /// countdown such as "5s" / "5秒"). Tune after collecting real samples.
    public static let hongguoShortDrama = AdAutoAdvanceProfile(
        adMarkerKeywords: ["广告", "赞助", "推广", "品牌广告"],
        ctaKeywords: [
            "立即下载", "立即观看", "立即打开", "查看详情", "了解更多",
            "点击下载", "点击查看", "打开应用", "免费下载", "下载app",
        ],
        skipKeywords: ["跳过", "跳过广告", "关闭广告"],
        maxMarkerLength: 10,
        countdownRange: 0 ... 15,
        confirmationSamples: 2,
        countdownGoneGrace: 1.2,
        postCountdownDelay: 0.45,
        signalLossTimeout: 1.1,
        maxTrackingDuration: 25,
        cooldownDuration: 3.0,
        userInteractionSuppression: 1.5
    )
}

/// Text normalization and keyword/countdown extraction used by the detector.
public enum AdTextParser {
    public struct CountdownToken: Equatable, Sendable {
        public let value: Int
        /// True when the token itself contains a time unit ("s"/"秒") or
        /// "跳过", so a single sample is enough to trust it as a countdown.
        public let isExplicit: Bool

        public init(value: Int, isExplicit: Bool) {
            self.value = value
            self.isExplicit = isExplicit
        }
    }

    private static let ignoredPunctuation = CharacterSet(
        charactersIn: "·•|/\\-—–_,，、:：;；\"“”'‘’()（）[]【】<>《》"
    )

    /// NFKC-fold, lowercase, strip whitespace and common decorative separators.
    public static func normalized(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let scalars = folded.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !ignoredPunctuation.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    public static func isAdMarker(_ raw: String, profile: AdAutoAdvanceProfile) -> Bool {
        let text = normalized(raw)
        guard !text.isEmpty, text.count <= profile.maxMarkerLength else { return false }
        return profile.adMarkerKeywords.contains { keyword in
            text.contains(normalized(keyword))
        }
    }

    public static func containsKeyword(_ raw: String, keywords: [String]) -> Bool {
        let text = normalized(raw)
        guard !text.isEmpty else { return false }
        return keywords.contains { keyword in
            text.contains(normalized(keyword))
        }
    }

    /// Extracts a short countdown number from a single OCR token such as
    /// "5s", "5秒", "跳过 5s", "广告 5s", "5s 跳过" or a bare "5".
    public static func countdown(
        in raw: String,
        range: ClosedRange<Int> = 0 ... 15
    ) -> CountdownToken? {
        let original = normalized(raw)
        guard !original.isEmpty, original.count <= 10 else { return nil }

        var text = original
        let prefixes = ["跳过广告", "跳过", "关闭广告", "广告创意", "广告", "关闭"]
        let suffixes = ["跳过广告", "跳过", "广告", "关闭"]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where text.hasPrefix(prefix) && text.count > prefix.count {
                text.removeFirst(prefix.count)
                stripped = true
            }
            for suffix in suffixes where text.hasSuffix(suffix) && text.count > suffix.count {
                text.removeLast(suffix.count)
                stripped = true
            }
        }

        var hasUnit = false
        if text.hasSuffix("秒") || text.hasSuffix("s") {
            hasUnit = true
            text.removeLast()
        }
        guard !text.isEmpty,
              text.count <= 2,
              text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(text),
              range.contains(value)
        else { return nil }

        let explicit = hasUnit || original.contains("跳过") || original.contains("秒")
        return CountdownToken(value: value, isExplicit: explicit)
    }
}

/// Pure-logic ad state machine. Feed it OCR observations sampled at ~2 fps;
/// it emits `shouldAdvance` once when a countdown was seen on an ad overlay and
/// then disappeared while the ad page remained on screen.
public struct AdAutoAdvanceDetector: Sendable {
    public let profile: AdAutoAdvanceProfile

    private enum State: Sendable {
        case idle
        case tracking(Tracking)
        case ending(Ending)
        case cooldown(until: TimeInterval)
    }

    private struct Tracking: Sendable {
        var startedAt: TimeInterval
        var lastSignalAt: TimeInterval
        var evidenceSamples: Int
        var markerSamples: Int
        var ctaSamples: Int
        var skipSamples: Int
        var countdownSamples: Int
        var explicitCountdownSeen: Bool
        var lastCountdownAt: TimeInterval?
        var lastCountdownValue: Int?
    }

    private struct Ending: Sendable {
        var tracking: Tracking
        var endingSince: TimeInterval
    }

    private struct FrameFeatures: Sendable {
        var hasAdMarker: Bool
        var hasCTA: Bool
        var hasSkip: Bool
        var countdown: Int?
        var explicitCountdown: Bool

        var hasAdContext: Bool { hasAdMarker || hasCTA || hasSkip }
        var hasAnySignal: Bool { hasAdContext || countdown != nil }
    }

    private var state: State = .idle
    private var suppressUntil: TimeInterval = 0

    public init(profile: AdAutoAdvanceProfile = .hongguoShortDrama) {
        self.profile = profile
    }

    public mutating func reset() {
        state = .idle
    }

    /// Cancels any in-progress tracking and suppresses detection briefly so
    /// residual frames from a manual swipe cannot trigger an automatic one.
    public mutating func noteUserInteraction(at timestamp: TimeInterval) {
        state = .idle
        suppressUntil = max(suppressUntil, timestamp + profile.userInteractionSuppression)
    }

    public mutating func observe(_ observation: AdFrameObservation) -> AdAutoAdvanceDecision {
        let timestamp = observation.timestamp

        if case let .cooldown(until) = state {
            if timestamp < until {
                return decision(.cooldown)
            }
            state = .idle
        }
        if timestamp < suppressUntil {
            return decision(.idle)
        }

        let features = extractFeatures(from: observation)

        switch state {
        case .idle:
            guard features.hasAdContext else { return decision(.idle) }
            var tracking = makeTracking(features: features, timestamp: timestamp)
            tracking.evidenceSamples = 1
            state = .tracking(tracking)
            return decision(.adCountdown(tracking.lastCountdownValue))

        case let .tracking(tracking):
            return observeTracking(tracking, features: features, timestamp: timestamp)

        case let .ending(ending):
            return observeEnding(ending, features: features, timestamp: timestamp)

        case .cooldown:
            return decision(.cooldown)
        }
    }

    // MARK: - State transitions

    private mutating func observeTracking(
        _ initial: Tracking,
        features: FrameFeatures,
        timestamp: TimeInterval
    ) -> AdAutoAdvanceDecision {
        var tracking = initial

        if timestamp - tracking.startedAt > profile.maxTrackingDuration {
            state = .idle
            return decision(.idle)
        }
        if timestamp - tracking.lastSignalAt > profile.signalLossTimeout, !features.hasAnySignal {
            state = .idle
            return decision(.idle)
        }

        if features.hasAdContext {
            tracking.lastSignalAt = timestamp
            tracking.evidenceSamples += 1
            if features.hasAdMarker { tracking.markerSamples += 1 }
            if features.hasCTA { tracking.ctaSamples += 1 }
            if features.hasSkip { tracking.skipSamples += 1 }
        }
        if let countdown = features.countdown {
            tracking.lastSignalAt = timestamp
            tracking.countdownSamples += 1
            tracking.lastCountdownAt = timestamp
            tracking.lastCountdownValue = countdown
            if features.explicitCountdown {
                tracking.explicitCountdownSeen = true
            }
        }

        let confirmed = tracking.evidenceSamples >= profile.confirmationSamples
            && (tracking.markerSamples > 0 || tracking.ctaSamples > 0 || tracking.skipSamples > 0)
        let countdownConfirmed = tracking.countdownSamples > 0
            && (tracking.explicitCountdownSeen || tracking.countdownSamples >= 2)
        let countdownGone = features.countdown == nil
            && features.hasAdContext
            && tracking.lastCountdownAt.map { timestamp - $0 >= profile.countdownGoneGrace } == true

        if confirmed, countdownConfirmed, countdownGone {
            state = .ending(Ending(tracking: tracking, endingSince: timestamp))
            return decision(.adEnding)
        }

        state = .tracking(tracking)
        return decision(.adCountdown(tracking.lastCountdownValue))
    }

    private mutating func observeEnding(
        _ initial: Ending,
        features: FrameFeatures,
        timestamp: TimeInterval
    ) -> AdAutoAdvanceDecision {
        var ending = initial

        if timestamp - ending.tracking.startedAt > profile.maxTrackingDuration {
            state = .idle
            return decision(.idle)
        }

        // Countdown reappeared (for example OCR missed it for one sample):
        // resume tracking instead of firing early.
        if let countdown = features.countdown {
            ending.tracking.lastSignalAt = timestamp
            ending.tracking.countdownSamples += 1
            ending.tracking.lastCountdownAt = timestamp
            ending.tracking.lastCountdownValue = countdown
            if features.explicitCountdown {
                ending.tracking.explicitCountdownSeen = true
            }
            if features.hasAdContext {
                ending.tracking.evidenceSamples += 1
            }
            state = .tracking(ending.tracking)
            return decision(.adCountdown(countdown))
        }

        // The ad overlay disappeared entirely: the app advanced by itself or
        // the user swiped manually. Never swipe in this case.
        guard features.hasAdContext else {
            state = .idle
            return decision(.idle)
        }

        if timestamp - ending.endingSince >= profile.postCountdownDelay {
            state = .cooldown(until: timestamp + profile.cooldownDuration)
            return AdAutoAdvanceDecision(phase: .cooldown, shouldAdvance: true, statusText: nil)
        }

        state = .ending(ending)
        return decision(.adEnding)
    }

    // MARK: - Features

    private func makeTracking(features: FrameFeatures, timestamp: TimeInterval) -> Tracking {
        Tracking(
            startedAt: timestamp,
            lastSignalAt: timestamp,
            evidenceSamples: 0,
            markerSamples: features.hasAdMarker ? 1 : 0,
            ctaSamples: features.hasCTA ? 1 : 0,
            skipSamples: features.hasSkip ? 1 : 0,
            countdownSamples: features.countdown == nil ? 0 : 1,
            explicitCountdownSeen: features.countdown != nil && features.explicitCountdown,
            lastCountdownAt: features.countdown == nil ? nil : timestamp,
            lastCountdownValue: features.countdown
        )
    }

    private func extractFeatures(from observation: AdFrameObservation) -> FrameFeatures {
        var hasAdMarker = false
        var hasCTA = false
        var hasSkip = false
        var countdown: AdTextParser.CountdownToken?

        for item in observation.texts {
            if AdTextParser.isAdMarker(item.text, profile: profile) {
                hasAdMarker = true
            }
            if AdTextParser.containsKeyword(item.text, keywords: profile.ctaKeywords) {
                hasCTA = true
            }
            if AdTextParser.containsKeyword(item.text, keywords: profile.skipKeywords) {
                hasSkip = true
            }
            if countdown == nil,
               let token = AdTextParser.countdown(in: item.text, range: profile.countdownRange)
            {
                countdown = token
            }
        }

        let hasAdContext = hasAdMarker || hasCTA || hasSkip
        // Bare numbers only count in an ad context; a number in normal video
        // subtitles or a title must not start a countdown.
        let acceptedCountdown = (hasAdContext || countdown?.isExplicit == true) ? countdown : nil

        return FrameFeatures(
            hasAdMarker: hasAdMarker,
            hasCTA: hasCTA,
            hasSkip: hasSkip,
            countdown: acceptedCountdown?.value,
            explicitCountdown: acceptedCountdown?.isExplicit ?? false
        )
    }

    private func decision(_ phase: AdAutoAdvancePhase) -> AdAutoAdvanceDecision {
        AdAutoAdvanceDecision(phase: phase, shouldAdvance: false, statusText: phase.statusText)
    }
}

/// A scheduled absolute-pointer report for the programmatic swipe gesture.
public struct HIDAutoSwipeStep: Equatable, Sendable {
    /// Delay to wait before sending this report.
    public let delay: TimeInterval
    public let report: HIDPointerReport

    public init(delay: TimeInterval, report: HIDPointerReport) {
        self.delay = delay
        self.report = report
    }
}

/// Builds the report sequence for an upward swipe using the AssistiveTouch
/// absolute pointer: move (no button) → settle → press → interpolated drag →
/// release. Reports are intentionally spaced in time; the BLE pointer queue
/// keeps only the newest few reports, so callers must send them step by step.
public enum HIDAutoSwipeGesture {
    public static func swipeUp(
        from start: NormalizedInputPoint = NormalizedInputPoint(x: 0.5, y: 0.78),
        to end: NormalizedInputPoint = NormalizedInputPoint(x: 0.5, y: 0.24),
        settleDelay: TimeInterval = 0.08,
        moveDuration: TimeInterval = 0.22,
        stepCount: Int = 8,
        releaseDelay: TimeInterval = 0.02
    ) -> [HIDAutoSwipeStep] {
        let steps = max(2, stepCount)
        var plan: [HIDAutoSwipeStep] = [
            HIDAutoSwipeStep(
                delay: 0,
                report: HIDPointerReport(buttons: [], x: start.hidX, y: start.hidY)
            ),
            HIDAutoSwipeStep(
                delay: max(0, settleDelay),
                report: HIDPointerReport(buttons: [.left], x: start.hidX, y: start.hidY)
            ),
        ]
        let stepDelay = max(0, moveDuration) / Double(steps)
        for index in 1 ... steps {
            let progress = Double(index) / Double(steps)
            let point = NormalizedInputPoint(
                x: start.x + (end.x - start.x) * progress,
                y: start.y + (end.y - start.y) * progress
            )
            plan.append(
                HIDAutoSwipeStep(
                    delay: stepDelay,
                    report: HIDPointerReport(buttons: [.left], x: point.hidX, y: point.hidY)
                )
            )
        }
        plan.append(
            HIDAutoSwipeStep(
                delay: max(0, releaseDelay),
                report: HIDPointerReport(buttons: [], x: end.hidX, y: end.hidY)
            )
        )
        return plan
    }

    public static var swipeUpTotalDuration: TimeInterval {
        swipeUp().reduce(0) { $0 + $1.delay }
    }
}

/// Persisted opt-in switch for the ad auto-advance feature (default off).
public enum AdAutoAdvancePreferences {
    public static let enabledKey = "com.castdock.adAutoAdvance.enabled"

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? false
    }

    public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey)
    }
}
