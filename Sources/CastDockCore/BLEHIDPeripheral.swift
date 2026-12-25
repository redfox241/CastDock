@preconcurrency import CoreBluetooth
import Combine
import Foundation

public enum BLEHIDState: Equatable, Sendable {
    case idle
    case poweredOff
    case unauthorized
    case unsupported
    case advertising
    case ready
    case error(String)

    public var displayName: String {
        switch self {
        case .idle: "未启动"
        case .poweredOff: "蓝牙未开启"
        case .unauthorized: "无蓝牙权限"
        case .unsupported: "蓝牙不支持外设模式"
        case .advertising: "等待 iPhone 连接"
        case .ready: "已连接"
        case let .error(message): "错误：\(message)"
        }
    }
}

@MainActor
public protocol BLEHIDControlling: AnyObject {
    var state: BLEHIDState { get }
    var onStateChanged: ((BLEHIDState) -> Void)? { get set }
    func start()
    func stop()
    func send(_ action: RemoteControlAction) -> Bool
    func sendPointer(_ report: HIDPointerReport) -> Bool
    func sendKeyboardStroke(_ stroke: HIDKeyboardStroke) -> Bool
    func sendConsumer(_ report: HIDConsumerReport) -> Bool
}

/// Self-developed Bluetooth HID over GATT (HOGP) peripheral built on
/// CoreBluetooth.
///
/// GATT layout (all UUIDs in full 128-bit Bluetooth Base UUID form because
/// CBPeripheralManager refuses 16-bit reserved UUIDs in `addService`):
/// - Battery Service 0x180F (Battery Level 0x2A19)
/// - Device Information 0x180A (Manufacturer, Model, PnP ID)
/// - HID Service 0x1812: Protocol Mode, HID Information, Control Point,
///   Boot Mouse Input, Boot Keyboard Input, Boot Keyboard Output, Report Map,
///   and four Report characteristics:
///     Report ID 1 input  – absolute pointer (6 bytes, incl. wheel)
///     Report ID 2 input  – keyboard (8 bytes)
///     Report ID 4 input  – consumer control (2 bytes)
///     Report ID 3 output – keyboard LEDs (1 byte)
///
/// Advertising uses the 16-bit HID service UUID and a local name capped to
/// 22 UTF-8 bytes so both fit in a legacy 31-byte advertising packet.
@MainActor
public final class BLEHIDPeripheral: NSObject, ObservableObject, BLEHIDControlling, CBPeripheralManagerDelegate {
    nonisolated(unsafe) public static let batteryServiceUUID = CBUUID(string: "0000180F-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let batteryLevelUUID = CBUUID(string: "00002A19-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let hidServiceUUID = CBUUID(string: "00001812-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let hidServiceAdvertisedUUID = CBUUID(string: "1812")
    nonisolated(unsafe) public static let deviceInformationServiceUUID = CBUUID(string: "0000180A-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let manufacturerNameUUID = CBUUID(string: "00002A29-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let modelNumberUUID = CBUUID(string: "00002A24-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let pnpIDUUID = CBUUID(string: "00002A50-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let hidInformationUUID = CBUUID(string: "00002A4A-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let reportMapUUID = CBUUID(string: "00002A4B-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let controlPointUUID = CBUUID(string: "00002A4C-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let reportUUID = CBUUID(string: "00002A4D-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let protocolModeUUID = CBUUID(string: "00002A4E-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let bootMouseInputUUID = CBUUID(string: "00002A33-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let bootKeyboardInputUUID = CBUUID(string: "00002A22-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let bootKeyboardOutputUUID = CBUUID(string: "00002A32-0000-1000-8000-00805F9B34FB")
    nonisolated(unsafe) public static let reportReferenceUUID = CBUUID(string: "00002908-0000-1000-8000-00805F9B34FB")

    @Published public private(set) var state: BLEHIDState = .idle
    public var onStateChanged: ((BLEHIDState) -> Void)?
    public let advertisedName: String

    private enum ReportKind: Hashable {
        case pointer
        case keyboard
        case consumer

        var logName: String {
            switch self {
            case .pointer: "pointer"
            case .keyboard: "keyboard"
            case .consumer: "consumer"
            }
        }
    }

    private var manager: CBPeripheralManager?
    private var batteryService: CBMutableService?
    private var hidService: CBMutableService?
    private var deviceInformationService: CBMutableService?
    private var batteryLevelCharacteristic: CBMutableCharacteristic?
    private var hidInformationCharacteristic: CBMutableCharacteristic?
    private var reportMapCharacteristic: CBMutableCharacteristic?
    private var controlPointCharacteristic: CBMutableCharacteristic?
    private var protocolModeCharacteristic: CBMutableCharacteristic?
    private var pointerReportCharacteristic: CBMutableCharacteristic?
    private var keyboardReportCharacteristic: CBMutableCharacteristic?
    private var consumerReportCharacteristic: CBMutableCharacteristic?
    private var keyboardLEDOutputCharacteristic: CBMutableCharacteristic?
    private var bootMouseCharacteristic: CBMutableCharacteristic?
    private var bootKeyboardInputCharacteristic: CBMutableCharacteristic?
    private var bootKeyboardOutputCharacteristic: CBMutableCharacteristic?

    private var protocolModeValue = Data([0x01]) // 0x01 = Report Protocol Mode
    private var addedServices: Set<CBUUID> = []
    private var serviceAddFailed = false
    private var servicesReady = false
    private var subscribedCentral: CBCentral?
    private var subscribedTargets: [ReportKind: [CBMutableCharacteristic]] = [:]
    private var pointerQueue: [Data] = []
    private var keyboardQueue: [Data] = []
    private var consumerQueue: [Data] = []
    private var pendingStrokes: [HIDKeyboardStroke] = []
    private var strokeTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private var started = false
    private var lastPointerReport = Data(repeating: 0, count: HIDPointerReport.reportLength)
    private var lastKeyboardReport = Data(repeating: 0, count: HIDKeyboardReport.reportLength)
    private var lastConsumerReport = Data(repeating: 0, count: HIDConsumerReport.reportLength)
    private var pointerNotifyFailureCount = 0
    private var lastPointerRejectedLogTime: TimeInterval = 0
    private var pointerInputActiveLogged = false

    public init(advertisedName: String = BLEHIDPeripheral.defaultAdvertisedName()) {
        self.advertisedName = Self.truncatedAdvertisedName(advertisedName)
        super.init()
    }

    /// The advertised local name (the Mac computer name) capped to 22 UTF-8
    /// bytes so the 16-bit HID service UUID still fits in a legacy advertising
    /// packet.
    public static func defaultAdvertisedName() -> String {
        let hostName = Host.current().localizedName
            ?? ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "")
        return truncatedAdvertisedName(hostName)
    }

    public static func truncatedAdvertisedName(_ name: String, maxUTF8Bytes: Int = 22) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "CastDock HID" }
        guard trimmed.utf8.count > maxUTF8Bytes else { return trimmed }
        var result = ""
        var used = 0
        for character in trimmed {
            let piece = String(character)
            let bytes = piece.utf8.count
            if used + bytes > maxUTF8Bytes { break }
            result.append(character)
            used += bytes
        }
        return result.isEmpty ? "CastDock HID" : result
    }

    public func start() {
        guard !started else { return }
        started = true
        let options: [String: Any] = [
            CBPeripheralManagerOptionShowPowerAlertKey: true,
        ]
        manager = CBPeripheralManager(delegate: self, queue: .main, options: options)
    }

    public func stop() {
        started = false
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager = nil
        batteryService = nil
        hidService = nil
        deviceInformationService = nil
        batteryLevelCharacteristic = nil
        hidInformationCharacteristic = nil
        reportMapCharacteristic = nil
        controlPointCharacteristic = nil
        protocolModeCharacteristic = nil
        pointerReportCharacteristic = nil
        keyboardReportCharacteristic = nil
        consumerReportCharacteristic = nil
        keyboardLEDOutputCharacteristic = nil
        bootMouseCharacteristic = nil
        bootKeyboardInputCharacteristic = nil
        bootKeyboardOutputCharacteristic = nil
        addedServices.removeAll()
        serviceAddFailed = false
        servicesReady = false
        subscribedCentral = nil
        protocolModeValue = Data([0x01])
        resetReportQueues()
        updateState(.idle)
    }

    // MARK: - Input sending

    /// Sends one toolbar action using HID keyboard reports. Returns false if no
    /// encrypted HID subscriber is connected yet.
    public func send(_ action: RemoteControlAction) -> Bool {
        guard canSendReport else { return false }
        for stroke in HIDKeyboardReport.strokes(for: action) {
            enqueueKeyboardStroke(stroke)
        }
        return true
    }

    /// Sends one absolute pointer report (position / buttons / wheel).
    public func sendPointer(_ report: HIDPointerReport) -> Bool {
        guard canSendReport else {
            logPointerRejectedIfNeeded()
            return false
        }
        if !pointerInputActiveLogged {
            pointerInputActiveLogged = true
            NSLog("[CastDock] BLE pointer input active")
        }
        enqueuePointer(report.reportData)
        return true
    }

    /// Queues one keyboard press + release stroke for typed text or shortcuts.
    public func sendKeyboardStroke(_ stroke: HIDKeyboardStroke) -> Bool {
        guard canSendReport else { return false }
        enqueueKeyboardStroke(stroke)
        return true
    }

    /// Sends one consumer control usage (e.g. volume up/down).
    public func sendConsumer(_ report: HIDConsumerReport) -> Bool {
        guard canSendReport else { return false }
        enqueueConsumer(report.reportData)
        return true
    }

    private var canSendReport: Bool {
        started && state == .ready && subscribedCentral != nil && !subscribedTargets.isEmpty
    }

    private func updateState(_ newState: BLEHIDState) {
        guard state != newState else { return }
        state = newState
        NSLog("[CastDock] BLE HID state: %@", newState.displayName)
        onStateChanged?(newState)
    }

    // MARK: - GATT services

    /// Builds all service objects and installs them in the order Battery →
    /// Device Information → HID (each next service is added from the previous
    /// one's `didAdd` callback, mirroring the attribute order iOS caches).
    private func publishServices() {
        guard let manager else { return }
        addedServices.removeAll()
        serviceAddFailed = false
        servicesReady = false
        resetReportQueues()
        manager.removeAllServices()

        let batteryLevel = CBMutableCharacteristic(
            type: Self.batteryLevelUUID,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: [.readEncryptionRequired]
        )
        batteryLevelCharacteristic = batteryLevel
        let battery = CBMutableService(type: Self.batteryServiceUUID, primary: true)
        battery.characteristics = [batteryLevel]
        batteryService = battery

        let manufacturer = CBMutableCharacteristic(
            type: Self.manufacturerNameUUID,
            properties: [.read],
            value: Data("CastDock".utf8),
            permissions: [.readable]
        )
        let model = CBMutableCharacteristic(
            type: Self.modelNumberUUID,
            properties: [.read],
            value: Data("CastDock HID".utf8),
            permissions: [.readable]
        )
        let pnpID = CBMutableCharacteristic(
            type: Self.pnpIDUUID,
            properties: [.read],
            value: Data([0x01, 0xFF, 0xFF, 0x01, 0x00, 0x01, 0x00]),
            permissions: [.readable]
        )
        let deviceInfo = CBMutableService(type: Self.deviceInformationServiceUUID, primary: true)
        deviceInfo.characteristics = [manufacturer, model, pnpID]
        deviceInformationService = deviceInfo

        // Writable characteristics must use a nil value (dynamic value);
        // CoreBluetooth asserts in addService for a static value with writes.
        let protocolMode = CBMutableCharacteristic(
            type: Self.protocolModeUUID,
            properties: [.read, .writeWithoutResponse],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )
        protocolModeCharacteristic = protocolMode

        let hidInfo = CBMutableCharacteristic(
            type: Self.hidInformationUUID,
            properties: [.read],
            value: Data([0x11, 0x01, 0x00, 0x03]), // bcdHID 1.11, country 0, RemoteWake + NormallyConnectable
            permissions: [.readEncryptionRequired]
        )
        hidInformationCharacteristic = hidInfo

        let controlPoint = CBMutableCharacteristic(
            type: Self.controlPointUUID,
            properties: [.writeWithoutResponse],
            value: nil,
            permissions: [.writeEncryptionRequired]
        )
        controlPointCharacteristic = controlPoint

        let bootMouse = CBMutableCharacteristic(
            type: Self.bootMouseInputUUID,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: [.readEncryptionRequired]
        )
        bootMouseCharacteristic = bootMouse

        let bootKeyboard = CBMutableCharacteristic(
            type: Self.bootKeyboardInputUUID,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: [.readEncryptionRequired]
        )
        bootKeyboardInputCharacteristic = bootKeyboard

        let bootKeyboardOut = CBMutableCharacteristic(
            type: Self.bootKeyboardOutputUUID,
            properties: [.read, .writeWithoutResponse, .write],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )
        bootKeyboardOutputCharacteristic = bootKeyboardOut

        let reportMap = CBMutableCharacteristic(
            type: Self.reportMapUUID,
            properties: [.read],
            value: Data(HIDReportMap.descriptor),
            permissions: [.readEncryptionRequired]
        )
        reportMapCharacteristic = reportMap

        // Input Report characteristics share UUID 0x2A4D; the Report Reference
        // descriptor (0x2908) tells the host which Report ID and type each
        // one carries. Order: mouse(1), keyboard(2), consumer(4), LED out(3).
        let pointerReport = makeInputReport(reference: HIDReportReference.pointerInput)
        pointerReportCharacteristic = pointerReport

        let keyboardReport = makeInputReport(reference: HIDReportReference.keyboardInput)
        keyboardReportCharacteristic = keyboardReport

        let consumerReport = makeInputReport(reference: HIDReportReference.consumerInput)
        consumerReportCharacteristic = consumerReport

        let ledOut = CBMutableCharacteristic(
            type: Self.reportUUID,
            properties: [.read, .writeWithoutResponse, .write],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )
        ledOut.descriptors = [
            CBMutableDescriptor(type: Self.reportReferenceUUID, value: HIDReportReference.keyboardLEDsOutput),
        ]
        keyboardLEDOutputCharacteristic = ledOut

        let hid = CBMutableService(type: Self.hidServiceUUID, primary: true)
        hid.characteristics = [
            protocolMode,
            hidInfo,
            controlPoint,
            bootMouse,
            bootKeyboard,
            bootKeyboardOut,
            reportMap,
            pointerReport,
            keyboardReport,
            consumerReport,
            ledOut,
        ]
        hidService = hid

        manager.add(battery)
    }

    private func makeInputReport(reference: Data) -> CBMutableCharacteristic {
        let characteristic = CBMutableCharacteristic(
            type: Self.reportUUID,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: [.readEncryptionRequired]
        )
        characteristic.descriptors = [
            CBMutableDescriptor(type: Self.reportReferenceUUID, value: reference),
        ]
        return characteristic
    }

    private func startAdvertising() {
        guard let manager, manager.state == .poweredOn, !manager.isAdvertising, subscribedCentral == nil else { return }
        let data: [String: Any] = [
            CBAdvertisementDataLocalNameKey: advertisedName,
            CBAdvertisementDataServiceUUIDsKey: [Self.hidServiceAdvertisedUUID],
        ]
        manager.startAdvertising(data)
    }

    private func scheduleRetry() {
        guard started else { return }
        retryTask?.cancel()
        let delay = min(5.0, 0.5 * pow(2.0, Double(min(retryAttempt, 4))))
        retryAttempt += 1
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.retryNow()
        }
    }

    private func retryNow() {
        retryTask = nil
        guard started, let manager, manager.state == .poweredOn else { return }
        if !servicesReady {
            publishServices()
        } else if subscribedCentral == nil {
            startAdvertising()
        }
    }

    // MARK: - Report queues

    private func resetReportQueues() {
        strokeTask?.cancel()
        strokeTask = nil
        pendingStrokes.removeAll()
        pointerQueue.removeAll()
        keyboardQueue.removeAll()
        consumerQueue.removeAll()
        subscribedTargets.removeAll()
        pointerNotifyFailureCount = 0
        pointerInputActiveLogged = false
        lastPointerReport = Data(repeating: 0, count: HIDPointerReport.reportLength)
        lastKeyboardReport = Data(repeating: 0, count: HIDKeyboardReport.reportLength)
        lastConsumerReport = Data(repeating: 0, count: HIDConsumerReport.reportLength)
    }

    private func enqueuePointer(_ data: Data) {
        lastPointerReport = data
        pointerQueue.append(data)
        if pointerQueue.count > 6 {
            pointerQueue.removeFirst(pointerQueue.count - 6)
        }
        flushPointerQueue()
    }

    private func enqueueKeyboard(_ data: Data) {
        lastKeyboardReport = data
        keyboardQueue.append(data)
        flushKeyboardQueue()
    }

    private func enqueueConsumer(_ data: Data) {
        lastConsumerReport = data
        consumerQueue.append(data)
        if consumerQueue.count > 4 {
            consumerQueue.removeFirst(consumerQueue.count - 4)
        }
        flushConsumerQueue()
    }

    private func flushPointerQueue() {
        guard let manager, manager.state == .poweredOn, let central = subscribedCentral,
              state == .ready, let targets = subscribedTargets[.pointer], !targets.isEmpty
        else { return }
        while let next = pointerQueue.first {
            var allSent = true
            for target in targets where !manager.updateValue(next, for: target, onSubscribedCentrals: [central]) {
                allSent = false
            }
            if allSent {
                pointerQueue.removeFirst()
            } else {
                if pointerNotifyFailureCount == 0 {
                    NSLog("[CastDock] BLE pointer notify back-pressure (queue=%d)", pointerQueue.count)
                }
                pointerNotifyFailureCount += 1
                return
            }
        }
        if pointerNotifyFailureCount > 0 {
            NSLog("[CastDock] BLE pointer notify recovered after %d failures", pointerNotifyFailureCount)
            pointerNotifyFailureCount = 0
        }
    }

    private func flushKeyboardQueue() {
        guard let manager, manager.state == .poweredOn, let central = subscribedCentral,
              state == .ready, let targets = subscribedTargets[.keyboard], !targets.isEmpty
        else { return }
        while let next = keyboardQueue.first {
            var allSent = true
            for target in targets where !manager.updateValue(next, for: target, onSubscribedCentrals: [central]) {
                allSent = false
            }
            if allSent {
                keyboardQueue.removeFirst()
            } else {
                return
            }
        }
    }

    private func flushConsumerQueue() {
        guard let manager, manager.state == .poweredOn, let central = subscribedCentral,
              state == .ready, let targets = subscribedTargets[.consumer], !targets.isEmpty
        else { return }
        while let next = consumerQueue.first {
            var allSent = true
            for target in targets where !manager.updateValue(next, for: target, onSubscribedCentrals: [central]) {
                allSent = false
            }
            if allSent {
                consumerQueue.removeFirst()
            } else {
                return
            }
        }
    }

    private func enqueueKeyboardStroke(_ stroke: HIDKeyboardStroke) {
        pendingStrokes.append(stroke)
        drainKeyboardStrokes()
    }

    private func logPointerRejectedIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPointerRejectedLogTime > 2.0 else { return }
        lastPointerRejectedLogTime = now
        NSLog(
            "[CastDock] BLE pointer rejected: started=%d state=%@ central=%d kinds=%@",
            started ? 1 : 0,
            state.displayName,
            subscribedCentral == nil ? 0 : 1,
            subscribedTargets.keys.map(\.logName).sorted().joined(separator: ",")
        )
    }

    private func drainKeyboardStrokes() {
        guard strokeTask == nil, state == .ready, let stroke = pendingStrokes.first else { return }
        pendingStrokes.removeFirst()
        enqueueKeyboard(stroke.press)
        let hold = min(max(stroke.holdDuration, 0.005), 1.0)
        strokeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            guard let self, !Task.isCancelled, self.state == .ready else { return }
            self.enqueueKeyboard(stroke.release)
            try? await Task.sleep(nanoseconds: 15_000_000)
            guard !Task.isCancelled, self.state == .ready else { return }
            self.strokeTask = nil
            self.drainKeyboardStrokes()
        }
    }

    // MARK: - CBPeripheralManagerDelegate
    // Callbacks are delivered on the main queue (CBPeripheralManager queue: .main).

    public nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            self.handleUpdateState(peripheral)
        }
    }

    public nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didAdd service: CBService,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            self.handleDidAdd(service: service, error: error)
        }
    }

    public nonisolated func peripheralManagerDidStartAdvertising(
        _ peripheral: CBPeripheralManager,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            self.handleDidStartAdvertising(error: error)
        }
    }

    public nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        MainActor.assumeIsolated {
            self.handleReadRequest(request)
        }
    }

    public nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        var protocolModeWrites: [Data] = []
        for request in requests {
            NSLog(
                "[CastDock] BLE write: %@ len=%d value=%@",
                request.characteristic.uuid.uuidString,
                request.value?.count ?? -1,
                request.value.map { $0.map { String(format: "%02X", $0) }.joined() } ?? ""
            )
            if request.characteristic.uuid == Self.protocolModeUUID,
               let value = request.value, value.count == 1, value[0] == 0x00 || value[0] == 0x01
            {
                protocolModeWrites.append(value)
            }
            peripheral.respond(to: request, withResult: .success)
        }
        guard !protocolModeWrites.isEmpty else { return }
        MainActor.assumeIsolated {
            if let last = protocolModeWrites.last {
                self.protocolModeValue = last
            }
        }
    }

    public nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        MainActor.assumeIsolated {
            self.handleSubscribe(central: central, characteristic: characteristic)
        }
    }

    public nonisolated func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        MainActor.assumeIsolated {
            self.handleUnsubscribe(central: central, characteristic: characteristic)
        }
    }

    public nonisolated func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            self.flushPointerQueue()
            self.flushKeyboardQueue()
            self.flushConsumerQueue()
        }
    }

    private func handleUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            retryTask?.cancel()
            retryTask = nil
            retryAttempt = 0
            publishServices()
        case .poweredOff:
            resetReportQueues()
            subscribedCentral = nil
            updateState(.poweredOff)
        case .unauthorized:
            updateState(.unauthorized)
        case .unsupported:
            updateState(.unsupported)
        case .resetting:
            updateState(.poweredOff)
        case .unknown:
            updateState(.idle)
        @unknown default:
            updateState(.idle)
        }
    }

    private func handleDidAdd(service: CBService, error: Error?) {
        if let error {
            NSLog("[CastDock] BLE didAdd service %@ failed: %@", service.uuid.uuidString, error.localizedDescription)
            servicesReady = false
            serviceAddFailed = true
            updateState(.error(error.localizedDescription))
            scheduleRetry()
            return
        }
        addedServices.insert(service.uuid)
        guard !serviceAddFailed, let manager else { return }
        switch service.uuid {
        case Self.batteryServiceUUID:
            if let deviceInformationService {
                manager.add(deviceInformationService)
            }
        case Self.deviceInformationServiceUUID:
            if let hidService {
                manager.add(hidService)
            }
        case Self.hidServiceUUID:
            servicesReady = true
            retryAttempt = 0
            startAdvertising()
        default:
            break
        }
    }

    private func handleDidStartAdvertising(error: Error?) {
        if let error {
            NSLog("[CastDock] BLE startAdvertising failed: %@", error.localizedDescription)
            updateState(.error(error.localizedDescription))
            scheduleRetry()
            return
        }
        if subscribedCentral == nil {
            updateState(.advertising)
            retryAttempt = 0
        }
    }

    private func descriptorReference(of characteristic: CBCharacteristic) -> Data? {
        characteristic.descriptors?
            .first(where: { $0.uuid == Self.reportReferenceUUID })?
            .value as? Data
    }

    /// Resolves which report kind an incoming HID characteristic carries and
    /// the local characteristic object to notify.
    private func subscriptionTarget(for characteristic: CBCharacteristic) -> (kind: ReportKind, target: CBMutableCharacteristic)? {
        if let c = pointerReportCharacteristic, characteristic === c { return (.pointer, c) }
        if let c = keyboardReportCharacteristic, characteristic === c { return (.keyboard, c) }
        if let c = consumerReportCharacteristic, characteristic === c { return (.consumer, c) }
        if let c = bootMouseCharacteristic, characteristic === c { return (.pointer, c) }
        if let c = bootKeyboardInputCharacteristic, characteristic === c { return (.keyboard, c) }

        // Fallback for characteristic copies created by the delegate.
        if characteristic.uuid == Self.bootMouseInputUUID, let c = bootMouseCharacteristic {
            return (.pointer, c)
        }
        if characteristic.uuid == Self.bootKeyboardInputUUID, let c = keyboardReportCharacteristic {
            return (.keyboard, c)
        }
        if characteristic.uuid == Self.reportUUID,
           let reference = descriptorReference(of: characteristic),
           reference.count >= 2
        {
            switch reference[0] {
            case HIDPointerReport.reportID:
                if let c = pointerReportCharacteristic { return (.pointer, c) }
            case HIDKeyboardReport.reportID:
                if let c = keyboardReportCharacteristic { return (.keyboard, c) }
            case HIDConsumerReport.reportID:
                if let c = consumerReportCharacteristic { return (.consumer, c) }
            default:
                break
            }
            return nil
        }
        return nil
    }

    private func handleReadRequest(_ request: CBATTRequest) {
        let uuid = request.characteristic.uuid
        NSLog("[CastDock] BLE read: %@ offset=%d", uuid.uuidString, request.offset)
        let value: Data
        if uuid == Self.reportUUID {
            let kind: ReportKind? = subscriptionTarget(for: request.characteristic)?.kind
                ?? descriptorReference(of: request.characteristic)?.first.flatMap(Self.reportKind(forReportID:))
            switch kind {
            case .pointer:
                value = lastPointerReport
            case .keyboard:
                value = lastKeyboardReport
            case .consumer:
                value = lastConsumerReport
            case nil:
                value = Data()
            }
        } else if uuid == Self.bootMouseInputUUID {
            value = lastPointerReport
        } else if uuid == Self.bootKeyboardInputUUID {
            value = lastKeyboardReport
        } else if uuid == Self.batteryLevelUUID {
            value = Data([100])
        } else if uuid == Self.protocolModeUUID {
            value = protocolModeValue
        } else {
            value = request.characteristic.value ?? Data()
        }
        guard request.offset >= 0, request.offset <= value.count else {
            manager?.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = value.subdata(in: request.offset ..< value.count)
        manager?.respond(to: request, withResult: .success)
    }

    private static func reportKind(forReportID reportID: UInt8) -> ReportKind? {
        switch reportID {
        case HIDPointerReport.reportID: .pointer
        case HIDKeyboardReport.reportID: .keyboard
        case HIDConsumerReport.reportID: .consumer
        default: nil
        }
    }

    private func handleSubscribe(central: CBCentral, characteristic: CBCharacteristic) {
        if characteristic.uuid == Self.batteryLevelUUID {
            return
        }
        guard let (kind, target) = subscriptionTarget(for: characteristic) else { return }
        subscribedCentral = central
        var targets = subscribedTargets[kind] ?? []
        if !targets.contains(where: { $0 === target }) {
            targets.append(target)
        }
        subscribedTargets[kind] = targets
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        manager?.stopAdvertising()
        updateState(.ready)
        NSLog(
            "[CastDock] BLE HID subscribed: %@ (uuid=%@ central=%@ kinds=%d)",
            kind.logName,
            characteristic.uuid.uuidString,
            central.identifier.uuidString,
            subscribedTargets.count
        )
        // Push an initial report so the host learns the input state.
        switch kind {
        case .pointer:
            enqueuePointer(lastPointerReport)
        case .keyboard:
            enqueueKeyboard(lastKeyboardReport)
        case .consumer:
            enqueueConsumer(lastConsumerReport)
        }
    }

    private func handleUnsubscribe(central: CBCentral, characteristic: CBCharacteristic) {
        guard let (kind, target) = subscriptionTarget(for: characteristic) else { return }
        guard var targets = subscribedTargets[kind] else { return }
        targets.removeAll { $0 === target }
        if targets.isEmpty {
            subscribedTargets.removeValue(forKey: kind)
        } else {
            subscribedTargets[kind] = targets
        }
        NSLog("[CastDock] BLE HID unsubscribed: %@ (remaining kinds: %d)", kind.logName, subscribedTargets.count)
        guard subscribedTargets.isEmpty else { return }
        subscribedCentral = nil
        resetReportQueues()
        updateState(.advertising)
        scheduleRetry()
    }
}
