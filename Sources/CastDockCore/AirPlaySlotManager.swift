import Combine
import Darwin
import Foundation

public struct AirPlaySlot: Identifiable, Equatable, Sendable {
    public let id: Int
    public var config: AirPlaySlotConfiguration
    public var phase: SlotPhase
    public var detail: String
    public var clientName: String?
    public var clientDeviceID: String?

    public init(config: AirPlaySlotConfiguration) {
        id = config.id
        self.config = config
        phase = .idle
        detail = "未启动"
    }
}

/// M0 orchestrator scaffold: manages 1...6 isolated AirPlay slots and launches one
/// patched UxPlay helper per slot. Bridge socket framing/rendering is implemented
/// in later milestones; missing helper binaries are reported without crashing.
@MainActor
public final class AirPlaySlotManager: ObservableObject {
    public static let helperEnvironmentKey = "CASTDOCK_HELPER"
    /// Override the directory containing a GStreamer layout (`lib/gstreamer-1.0`,
    /// `libexec/gstreamer-1.0/gst-plugin-scanner`). Useful for local builds.
    public static let gstreamerRootEnvironmentKey = "CASTDOCK_GSTREAMER_ROOT"

    @Published public private(set) var slots: [AirPlaySlot] = []
    @Published public private(set) var lastError: String?

    /// Forwarded for M2 video/audio consumers. Called on a background queue.
    public var onBridgeMessage: (@Sendable (Int, BridgeMessage) -> Void)?
    /// Called when an orchestrated slot's phase changes (including stop/failure).
    public var onSlotPhaseChanged: (@Sendable (Int, SlotPhase) -> Void)?

    private var processes: [Int: Process] = [:]
    private var bridgeClients: [Int: BridgeClient] = [:]
    private var bridgeAttemptTasks: [Int: Task<Void, Never>] = [:]
    private var outputBuffers: [Int: String] = [:]
    private let helperOverrideURL: URL?
    private let socketDirectory: URL
    private let maximumSlots: Int

    public init(
        initialSlotCount: Int = 1,
        maximumSlots: Int = AirPlaySlotConfiguration.maxSlots,
        helperURL: URL? = nil,
        socketDirectory: URL? = nil
    ) {
        self.maximumSlots = max(1, min(maximumSlots, AirPlaySlotConfiguration.maxSlots))
        helperOverrideURL = helperURL
        self.socketDirectory = socketDirectory ?? Self.defaultSocketDirectory()
        slots = AirPlaySlotConfiguration.defaults(count: initialSlotCount).map {
            AirPlaySlot(config: $0)
        }
    }

    public var canAddSlot: Bool { slots.count < maximumSlots }
    public var canRemoveSlot: Bool { slots.count > 1 }

    public func addSlot() {
        guard canAddSlot else { return }
        let id = nextAvailableSlotID()
        slots.append(AirPlaySlot(config: AirPlaySlotConfiguration(id: id)))
        slots.sort { $0.id < $1.id }
    }

    public func removeLastSlot() {
        guard canRemoveSlot, let last = slots.max(by: { $0.id < $1.id }) else { return }
        stopSlot(id: last.id)
        slots.removeAll { $0.id == last.id }
    }

    public func startAll() {
        for slot in slots where processes[slot.id] == nil {
            startSlot(id: slot.id)
        }
    }

    public func stopAll() {
        for id in Array(processes.keys) {
            stopSlot(id: id)
        }
    }

    /// Stops every helper and blocks briefly until the child processes have
    /// actually exited. Used during app/window shutdown so the next launch (or
    /// a verification helper) does not race with a still-terminating UxPlay
    /// helper for the same ports and advertisement names.
    public func terminateAllProcessesForExit(waitUpTo timeout: TimeInterval = 2.0) {
        let running = processes.values.filter { $0.isRunning }
        stopAll()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, running.contains(where: { $0.isRunning }) {
            Thread.sleep(forTimeInterval: 0.03)
        }
        let finalDeadline = Date().addingTimeInterval(0.4)
        while Date() < finalDeadline, running.contains(where: { $0.isRunning }) {
            Thread.sleep(forTimeInterval: 0.03)
        }
        for process in running where process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    public func startSlot(id: Int) {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
        guard processes[id] == nil else { return }

        guard let helperURL = resolvedHelperURL() else {
            updateSlot(id) {
                $0.phase = .failed
                $0.detail = "未找到 UxPlay helper。请先运行 scripts/build-uxplay.sh"
            }
            lastError = "UxPlay helper 尚未构建"
            return
        }

        let config = slots[index].config
        let socketURL = bridgeSocketURL(slotID: id)
        do {
            try FileManager.default.createDirectory(
                at: socketDirectory,
                withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(at: socketURL)
        } catch {
            updateSlot(id) { $0.phase = .failed; $0.detail = error.localizedDescription }
            lastError = error.localizedDescription
            return
        }

        let process = Process()
        process.executableURL = helperURL
        process.arguments = config.uxplayArguments(bridgeSocketPath: socketURL.path)
        process.environment = Self.helperEnvironment()

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        outputBuffers[id] = ""

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.appendHelperOutput(text, slotID: id)
            }
        }

        process.terminationHandler = { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cancelBridgeConnection(slotID: id)
                self.processes.removeValue(forKey: id)
                self.updateSlot(id) {
                    if finished.terminationStatus == 0 {
                        $0.phase = .stopped
                        $0.detail = "UxPlay 已停止"
                    } else if $0.phase != .stopped {
                        $0.phase = .failed
                        $0.detail = "UxPlay 异常退出 (\(finished.terminationStatus))"
                    }
                }
            }
        }

        do {
            try process.run()
            processes[id] = process
            updateSlot(id) {
                $0.phase = .starting
                $0.detail = "启动 UxPlay helper \(helperURL.lastPathComponent)…"
            }
            lastError = nil
            connectBridge(slotID: id, socketPath: socketURL.path)
        } catch {
            updateSlot(id) { $0.phase = .failed; $0.detail = error.localizedDescription }
            lastError = "无法启动 UxPlay helper：\(error.localizedDescription)"
        }
    }

    public func stopSlot(id: Int) {
        cancelBridgeConnection(slotID: id)
        guard let process = processes.removeValue(forKey: id) else {
            updateSlot(id) { $0.phase = .stopped; $0.detail = "已停止" }
            return
        }
        if process.isRunning {
            process.terminate()
        }
        updateSlot(id) { $0.phase = .stopped; $0.detail = "已停止" }
    }

    public func slot(id: Int) -> AirPlaySlot? {
        slots.first { $0.id == id }
    }

    public func recentHelperOutput(slotID: Int) -> String {
        outputBuffers[slotID] ?? ""
    }

    private func connectBridge(slotID: Int, socketPath: String) {
        bridgeAttemptTasks.removeValue(forKey: slotID)?.cancel()
        let client = BridgeClient(socketPath: socketPath)
        bridgeClients[slotID]?.close()
        bridgeClients[slotID] = client
        let forwardMessage = onBridgeMessage
        client.onMessage = { [weak self] message in
            forwardMessage?(slotID, message)
            Task { @MainActor [weak self] in
                self?.handleBridgeMessage(message, slotID: slotID)
            }
        }
        client.onDisconnect = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleBridgeDisconnect(slotID: slotID, client: client)
            }
        }
        attemptBridgeConnect(slotID: slotID, client: client, socketPath: socketPath, attempt: 0)
    }

    /// Runs one bounded connection attempt off the main actor. Failures and
    /// disconnects schedule the next attempt on the main actor so only a single
    /// task ever races for a slot's bridge socket.
    private func attemptBridgeConnect(slotID: Int, client: BridgeClient, socketPath: String, attempt: Int) {
        let task = Task.detached(priority: .userInitiated) { [weak self, weak client] in
            guard let client else { return }
            do {
                try client.connect(timeout: 0.5)
            } catch {
                if Task.isCancelled { return }
                await MainActor.run { [weak self, weak client] in
                    guard let self, let client, !Task.isCancelled,
                          self.bridgeClients[slotID] === client,
                          self.processes[slotID] != nil
                    else { return }
                    if let slot = self.slot(id: slotID), slot.phase == .starting {
                        self.updateSlot(slotID) {
                            $0.detail = attempt == 0
                                ? "等待 UxPlay bridge 就绪…"
                                : "重新连接 UxPlay bridge（第 \(attempt) 次）…"
                        }
                    }
                    self.scheduleBridgeAttempt(
                        slotID: slotID,
                        client: client,
                        socketPath: socketPath,
                        attempt: attempt + 1
                    )
                }
                return
            }
            await MainActor.run { [weak self, weak client] in
                guard let self, let client else { return }
                guard self.bridgeClients[slotID] === client, self.processes[slotID] != nil else {
                    client.close()
                    return
                }
                self.bridgeAttemptTasks[slotID] = nil
                if let slot = self.slot(id: slotID), slot.phase == .starting {
                    self.updateSlot(slotID) {
                        $0.phase = .advertising
                        $0.detail = "UxPlay bridge 已连接，等待设备"
                    }
                }
            }
        }
        bridgeAttemptTasks[slotID] = task
    }

    private func scheduleBridgeAttempt(slotID: Int, client: BridgeClient, socketPath: String, attempt: Int) {
        let delay: UInt64 = attempt <= 2 ? 150_000_000 : (attempt <= 6 ? 300_000_000 : 600_000_000)
        let task = Task { @MainActor [weak self, weak client] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, let client, !Task.isCancelled,
                  self.bridgeClients[slotID] === client,
                  self.processes[slotID] != nil
            else { return }
            self.attemptBridgeConnect(
                slotID: slotID,
                client: client,
                socketPath: socketPath,
                attempt: attempt
            )
        }
        bridgeAttemptTasks[slotID] = task
    }

    private func handleBridgeDisconnect(slotID: Int, client: BridgeClient) {
        guard bridgeClients[slotID] === client,
              processes[slotID] != nil,
              let slot = slot(id: slotID),
              slot.phase == .starting || slot.phase == .advertising || slot.phase == .streaming
        else { return }
        updateSlot(slotID) {
            $0.phase = .advertising
            $0.detail = "UxPlay bridge 断开，等待重连"
        }
        // The patched helper replays cached identity/config/state on reconnect.
        scheduleBridgeAttempt(
            slotID: slotID,
            client: client,
            socketPath: client.socketPath,
            attempt: 1
        )
    }

    private func cancelBridgeConnection(slotID: Int) {
        bridgeAttemptTasks.removeValue(forKey: slotID)?.cancel()
        bridgeClients.removeValue(forKey: slotID)?.close()
    }

    private func handleBridgeMessage(_ message: BridgeMessage, slotID: Int) {
        switch message {
        case let .hello(_, engineVersion):
            updateSlot(slotID) {
                $0.phase = .advertising
                $0.detail = "UxPlay bridge 已连接 (\(engineVersion))"
            }
        case let .state(phase, detail):
            updateSlot(slotID) {
                $0.phase = phase
                $0.detail = detail
            }
        case let .clientIdentity(name, deviceID):
            updateSlot(slotID) {
                if let name, !name.isEmpty { $0.clientName = name }
                if let deviceID, !deviceID.isEmpty { $0.clientDeviceID = deviceID }
            }
        case let .log(_, message):
            appendHelperOutput(message + "\n", slotID: slotID)
        default:
            break
        }
    }

    private func nextAvailableSlotID() -> Int {
        var candidate = 0
        while slots.contains(where: { $0.id == candidate }) { candidate += 1 }
        return candidate
    }

    private func updateSlot(_ id: Int, _ mutate: (inout AirPlaySlot) -> Void) {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
        let previousPhase = slots[index].phase
        mutate(&slots[index])
        let newPhase = slots[index].phase
        if previousPhase != newPhase {
            onSlotPhaseChanged?(id, newPhase)
        }
    }

    private func appendHelperOutput(_ text: String, slotID: Int) {
        var buffer = outputBuffers[slotID] ?? ""
        buffer += text
        if buffer.count > 32_000 {
            buffer = String(buffer.suffix(24_000))
        }
        outputBuffers[slotID] = buffer
    }

    private func resolvedHelperURL() -> URL? {
        if let helperOverrideURL {
            return FileManager.default.isExecutableFile(atPath: helperOverrideURL.path)
                ? helperOverrideURL
                : nil
        }
        if let overridePath = ProcessInfo.processInfo.environment[Self.helperEnvironmentKey],
           FileManager.default.isExecutableFile(atPath: overridePath)
        {
            return URL(fileURLWithPath: overridePath)
        }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/uxplay", isDirectory: false)
        return FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : nil
    }

    private func bridgeSocketURL(slotID: Int) -> URL {
        socketDirectory.appendingPathComponent("airplay-slot-\(slotID).sock")
    }

    private static func defaultSocketDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base
            .appendingPathComponent(AppInfo.bundleIdentifier, isDirectory: true)
            .appendingPathComponent("bridge", isDirectory: true)
    }

    private static func helperEnvironment() -> [String: String] {
        helperEnvironment(bundle: .main, environment: ProcessInfo.processInfo.environment)
    }

    /// Resolves the helper environment for a specific app bundle; exposed for
    /// packaging tests that verify the bundled GStreamer runtime paths.
    static func helperEnvironment(bundle: Bundle, environment: [String: String]) -> [String: String] {
        var env = environment
        guard env["GST_PLUGIN_PATH"] == nil else { return env }

        // Prefer an explicit local development root, then a dev/packaged runtime in
        // the app bundle, then the official system framework location.
        let explicitRoot = env[gstreamerRootEnvironmentKey]
        let bundledRuntime = bundle.resourceURL?
            .appendingPathComponent("gstreamer", isDirectory: true)
            .path
        let rootCandidates = [
            explicitRoot,
            bundledRuntime,
            "/Library/Frameworks/GStreamer.framework/Versions/1.0",
            "/Library/FrameWorks/GStreamer.framework/Versions/1.0",
        ].compactMap { $0 }

        for root in rootCandidates {
            let plugins = root + "/lib/gstreamer-1.0"
            guard FileManager.default.fileExists(atPath: plugins) else { continue }
            env["GST_PLUGIN_PATH"] = plugins
            env["GST_PLUGIN_PATH_1_0"] = plugins
            // CastDock helper instances only need the bundled/minimal plugin set.
            env["GST_PLUGIN_SYSTEM_PATH"] = plugins
            env["GST_PLUGIN_SYSTEM_PATH_1_0"] = plugins
            let scanner = root + "/libexec/gstreamer-1.0/gst-plugin-scanner"
            if FileManager.default.fileExists(atPath: scanner) {
                env["GST_PLUGIN_SCANNER"] = scanner
                env["GST_PLUGIN_SCANNER_1_0"] = scanner
            }
            if env["GST_REGISTRY"] == nil,
               let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            {
                let registryDirectory = caches.appendingPathComponent(AppInfo.bundleIdentifier, isDirectory: true)
                try? FileManager.default.createDirectory(at: registryDirectory, withIntermediateDirectories: true)
                env["GST_REGISTRY"] = registryDirectory.appendingPathComponent("gstreamer-registry.bin").path
            }
            break
        }

        // Fallback for a system Homebrew GStreamer install.
        if env["GST_PLUGIN_PATH"] == nil {
            let candidates = [
                "/opt/homebrew/lib/gstreamer-1.0",
                "/usr/local/lib/gstreamer-1.0",
                "/Library/Frameworks/GStreamer.framework/Versions/1.0/lib/gstreamer-1.0",
            ]
            if let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                env["GST_PLUGIN_PATH"] = found
            }
        }
        return env
    }
}
