import AVFoundation
import CoreBluetooth
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import CastDockCore
@testable import CastDockUI

private func makeAudioSampleBuffer(
    bytes: [UInt8],
    sampleRate: Double = 44_100,
    channels: UInt32 = 2,
    bits: UInt32 = 16,
    bigEndian: Bool = false,
    presentationTime: Int64 = 1_000_000
) -> CMSampleBuffer? {
    var asbd = AudioStreamBasicDescription(
        mSampleRate: sampleRate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger
            | kAudioFormatFlagIsPacked
            | (bigEndian ? kAudioFormatFlagIsBigEndian : 0),
        mBytesPerPacket: (bits / 8) * channels,
        mFramesPerPacket: 1,
        mBytesPerFrame: (bits / 8) * channels,
        mChannelsPerFrame: channels,
        mBitsPerChannel: bits,
        mReserved: 0
    )
    var formatDescription: CMAudioFormatDescription?
    let formatStatus = CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault,
        asbd: &asbd,
        layoutSize: 0,
        layout: nil,
        magicCookieSize: 0,
        magicCookie: nil,
        extensions: nil,
        formatDescriptionOut: &formatDescription
    )
    guard formatStatus == noErr, let formatDescription else { return nil }

    var blockBuffer: CMBlockBuffer?
    let blockStatus = CMBlockBufferCreateWithMemoryBlock(
        allocator: kCFAllocatorDefault,
        memoryBlock: nil,
        blockLength: bytes.count,
        blockAllocator: kCFAllocatorDefault,
        customBlockSource: nil,
        offsetToData: 0,
        dataLength: bytes.count,
        flags: 0,
        blockBufferOut: &blockBuffer
    )
    guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }
    let copyStatus = bytes.withUnsafeBytes { raw -> OSStatus in
        guard let base = raw.baseAddress else { return -1 }
        return CMBlockBufferReplaceDataBytes(
            with: base,
            blockBuffer: blockBuffer,
            offsetIntoDestination: 0,
            dataLength: bytes.count
        )
    }
    guard copyStatus == kCMBlockBufferNoErr else { return nil }

    var timing = CMSampleTimingInfo(
        duration: .invalid,
        presentationTimeStamp: CMTime(value: presentationTime, timescale: 1_000_000_000),
        decodeTimeStamp: .invalid
    )
    var sampleSize = bytes.count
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
    guard sampleStatus == noErr else { return nil }
    return sampleBuffer
}

struct USBPCMExtractorTests {
    @Test func extractsLittleEndianStereoPCMWithFormatAndTimestamp() throws {
        let bytes: [UInt8] = [0x00, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x01, 0x00]
        let sampleBuffer = try #require(makeAudioSampleBuffer(bytes: bytes, presentationTime: 2_500_000))
        let sample = try #require(USBPCMSampleExtractor.extract(from: sampleBuffer))
        #expect(sample.data == Data(bytes))
        #expect(sample.format == AudioStreamFormat(sampleRate: 44_100, channels: 2, bitsPerSample: 16))
        #expect(sample.presentationTime == 2_500_000)
    }

    @Test func normalizesBigEndianPCMToLittleEndian() throws {
        let bytes: [UInt8] = [0x7F, 0xFF, 0x80, 0x00]
        let sampleBuffer = try #require(makeAudioSampleBuffer(bytes: bytes, bigEndian: true))
        let sample = try #require(USBPCMSampleExtractor.extract(from: sampleBuffer))
        #expect(sample.data == Data([0xFF, 0x7F, 0x00, 0x80]))
    }

    @Test func rejectsNonPCMOrEmptyBuffers() throws {
        #expect(makeAudioSampleBuffer(bytes: []) == nil)
        #expect(USBPCMSampleExtractor.extract(from: try #require(makeAudioSampleBuffer(
            bytes: [0x00, 0x00],
            bits: 8
        ))) == nil)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var format: CMAudioFormatDescription?
        _ = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &format
        )
        if let format {
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sampleBuffer: CMSampleBuffer?
            let status = CMSampleBufferCreate(
                allocator: kCFAllocatorDefault,
                dataBuffer: nil,
                dataReady: false,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: format,
                sampleCount: 1,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sampleBuffer
            )
            if status == noErr, let sampleBuffer {
                #expect(USBPCMSampleExtractor.extract(from: sampleBuffer) == nil)
            }
        }
    }
}

@MainActor
struct HIDReportTests {
    @Test func reportMapAndKeyboardReportsMatchHOGPKeyboardLayout() {
        let pointerDescriptor = HIDPointerReport.descriptor
        #expect(pointerDescriptor.prefix(8) == [0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, HIDPointerReport.reportID])
        #expect(pointerDescriptor.last == 0xC0)
        #expect(pointerDescriptor.contains(0x38)) // Wheel usage inside the absolute pointer collection

        let descriptor = HIDKeyboardReport.descriptor
        #expect(descriptor.prefix(6) == [0x05, 0x01, 0x09, 0x06, 0xA1, 0x01])
        #expect(descriptor.prefix(8).suffix(2) == [0x85, HIDKeyboardReport.reportID])
        #expect(descriptor.contains(HIDReportID.keyboardLEDs.rawValue)) // LED output report ID 3
        #expect(descriptor.last == 0xC0)

        let consumerDescriptor = HIDConsumerReport.descriptor
        #expect(consumerDescriptor.prefix(8) == [0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, HIDConsumerReport.reportID])
        #expect(consumerDescriptor.last == 0xC0)

        #expect(HIDReportMap.descriptor == pointerDescriptor + descriptor + consumerDescriptor)
        #expect(HIDReportReference.pointerInput == Data([HIDPointerReport.reportID, 0x01]))
        #expect(HIDReportReference.keyboardInput == Data([HIDKeyboardReport.reportID, 0x01]))
        #expect(HIDReportReference.keyboardLEDsOutput == Data([HIDReportID.keyboardLEDs.rawValue, 0x02]))
        #expect(HIDReportReference.consumerInput == Data([HIDConsumerReport.reportID, 0x01]))
        #expect(HIDKeyboardReport.reportReferenceInput == [HIDKeyboardReport.reportID, 0x01])

        let consumer = HIDConsumerReport(usage: HIDConsumerReport.volumeIncrement)
        #expect(consumer.reportData == Data([0xE9, 0x00]))
        #expect(HIDConsumerReport.releaseReport.reportData == Data([0x00, 0x00]))

        let home = HIDKeyboardReport.strokes(for: .home)
        #expect(home.count == 1)
        #expect(home[0].press.count == 8)
        #expect(home[0].press[0] == HIDModifiers.leftGUI.rawValue)
        #expect(home[0].press[2] == HIDKeyboardReport.Key.h)
        #expect(home[0].release == Data(repeating: 0, count: 8))

        for action in RemoteControlAction.allCases {
            let strokes = HIDKeyboardReport.strokes(for: action)
            #expect(!strokes.isEmpty)
            #expect(strokes[0].press != strokes[0].release)
            #expect(strokes[0].press[0] != 0)
            #expect(strokes[0].press[2] != 0)
            #expect(strokes[0].release.allSatisfy { $0 == 0 })
        }
    }

    @Test func bleHIDPeripheralUUIDsAndInitialStateAreSafeBeforeStart() {
        let peripheral = BLEHIDPeripheral(advertisedName: "CastDock Test Mac")
        #expect(peripheral.state == .idle)
        #expect(peripheral.advertisedName == "CastDock Test Mac")
        #expect(!peripheral.send(.home))
        #expect(!peripheral.sendPointer(HIDPointerReport(x: 100, y: 200)))
        #expect(!peripheral.sendKeyboardStroke(HIDKeyboardReport.stroke(modifiers: [], keys: [HIDKeyboardReport.Key.a])))
        #expect(!peripheral.sendConsumer(HIDConsumerReport(usage: HIDConsumerReport.volumeIncrement)))
        #expect(BLEHIDPeripheral.hidServiceUUID == CBUUID(string: "1812"))
        #expect(BLEHIDPeripheral.deviceInformationServiceUUID == CBUUID(string: "180A"))
        #expect(BLEHIDPeripheral.batteryServiceUUID == CBUUID(string: "180F"))
        #expect(BLEHIDPeripheral.batteryLevelUUID == CBUUID(string: "2A19"))
        #expect(BLEHIDPeripheral.hidInformationUUID == CBUUID(string: "2A4A"))
        #expect(BLEHIDPeripheral.reportMapUUID == CBUUID(string: "2A4B"))
        #expect(BLEHIDPeripheral.controlPointUUID == CBUUID(string: "2A4C"))
        #expect(BLEHIDPeripheral.reportUUID == CBUUID(string: "2A4D"))
        #expect(BLEHIDPeripheral.protocolModeUUID == CBUUID(string: "2A4E"))
        #expect(BLEHIDPeripheral.bootMouseInputUUID == CBUUID(string: "2A33"))
        #expect(BLEHIDPeripheral.bootKeyboardInputUUID == CBUUID(string: "2A22"))
        #expect(BLEHIDPeripheral.bootKeyboardOutputUUID == CBUUID(string: "2A32"))
        #expect(BLEHIDPeripheral.reportReferenceUUID == CBUUID(string: "2908"))
        #expect(!BLEHIDPeripheral.defaultAdvertisedName().isEmpty)
        #expect(BLEHIDPeripheral.hidServiceAdvertisedUUID == CBUUID(string: "1812"))
        #expect(RemoteControlAction.allCases.map(\.displayName).count == 5)

        // Advertising name is capped on UTF-8 boundaries so it fits next to the
        // 16-bit HID service UUID in a 31-byte legacy advertisement.
        let longName = "Tab 的 MacBook Pro 测试设备"
        let truncated = BLEHIDPeripheral.truncatedAdvertisedName(longName, maxUTF8Bytes: 22)
        #expect(truncated.utf8.count <= 22)
        #expect(longName.hasPrefix(truncated))
        #expect(!truncated.isEmpty)
        #expect(BLEHIDPeripheral.truncatedAdvertisedName("   ") == "CastDock HID")
        #expect(BLEHIDPeripheral(advertisedName: longName).advertisedName.utf8.count <= 22)
    }
}

@MainActor
struct M4CoordinatorTests {
    @Test func usbCaptureRoutesVideoAndAudioIntoCoordinatorAndStops() async throws {
        let discovery = M4USBDiscovery(devices: [
            DeviceIdentity(name: "USB iPhone", identifier: "usb-001"),
        ])
        let monitor = USBDeviceMonitor(discovery: discovery)
        let factory = FakeUSBCaptureFactory()
        let coordinator = AirPlaySessionCoordinator(usbMonitor: monitor, usbCaptureFactory: factory)
        for _ in 0 ..< 100 where coordinator.usbDevices.first?.isCapturing != true {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.usbDevices.count == 1)
        #expect(coordinator.usbDevices.first?.identity.name == "USB iPhone")
        #expect(coordinator.usbDevices.first?.isCapturing == true)
        #expect(coordinator.usbWindowCount == 1)

        let controller = try #require(factory.controllers.first)
        let pixelBuffer = try #require(SyntheticVideoFactory.makeBGRA(width: 64, height: 32))
        controller.emitVideo(pixelBuffer, pts: CMTime(value: 1, timescale: 1_000))
        controller.emitAudio(USBPCMSample(
            data: Data(count: 4_410 * 4),
            format: AudioStreamFormat(sampleRate: 44_100, channels: 2, bitsPerSample: 16),
            presentationTime: 123
        ))
        for _ in 0 ..< 200 where coordinator.usbDevices.first?.frameCount != 1
            || coordinator.usbDevices.first?.audioBufferCount != 1
        {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.usbDevices.first?.frameCount == 1)
        #expect(coordinator.usbDevices.first?.audioBufferCount == 1)

        controller.emitError("test capture error")
        for _ in 0 ..< 100 where coordinator.usbDevices.first?.error == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.usbDevices.first?.error == "test capture error")

        coordinator.stopUSBMirror(id: "usb-001")
        #expect(coordinator.usbDevices.isEmpty)
        #expect(coordinator.usbWindowCount == 0)
        #expect(!controller.isCapturing)
        coordinator.shutdown()
    }

    @Test func failedUSBCaptureDoesNotTriggerSamePhoneWarning() async throws {
        let discovery = M4USBDiscovery(devices: [
            DeviceIdentity(name: "Alex's iPhone", identifier: "usb-fail"),
        ])
        let monitor = USBDeviceMonitor(discovery: discovery)
        let factory = FakeUSBCaptureFactory(startError: USBCaptureError.deviceNotFound)
        let coordinator = AirPlaySessionCoordinator(usbMonitor: monitor, usbCaptureFactory: factory)
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-m4-tests")
        )
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        manager.onBridgeMessage?(0, .clientIdentity(name: "Alex's iPhone", deviceID: "0xa4d1d2800b68"))
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(coordinator.usbDevices.count == 1)
        #expect(coordinator.usbDevices.first?.isCapturing == false)
        #expect(coordinator.usbDevices.first?.error != nil)
        #expect(coordinator.samePhoneWarnings.isEmpty)
        coordinator.shutdown()
    }

    @Test func activeUSBCaptureMatchesAirPlayPhoneForWarning() async throws {
        let discovery = M4USBDiscovery(devices: [
            DeviceIdentity(name: "Alex\u{2019}s iPhone", identifier: "usb-active"),
        ])
        let monitor = USBDeviceMonitor(discovery: discovery)
        let coordinator = AirPlaySessionCoordinator(
            usbMonitor: monitor,
            usbCaptureFactory: FakeUSBCaptureFactory()
        )
        for _ in 0 ..< 100 where !coordinator.usbDevices.contains(where: { $0.isCapturing }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-m4-tests")
        )
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        manager.onBridgeMessage?(0, .clientIdentity(name: "Alex's iPhone", deviceID: "0xa4d1d2800b68"))
        for _ in 0 ..< 100 where coordinator.samePhoneWarnings.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.samePhoneWarnings.count == 1)
        #expect(coordinator.samePhoneWarnings.first?.slotID == 0)
        coordinator.shutdown()
    }

    @Test func coordinatorStartsStopsAndSendsBLEHIDActions() async throws {
        let ble = FakeBLEHID()
        ble.state = .ready
        let monitor = USBDeviceMonitor(discovery: M4USBDiscovery(devices: []))
        let coordinator = AirPlaySessionCoordinator(
            usbMonitor: monitor,
            usbCaptureFactory: FakeUSBCaptureFactory(),
            bleHID: ble
        )
        #expect(coordinator.bluetoothState == .ready)
        coordinator.startBluetooth()
        #expect(ble.startCount == 1)
        for _ in 0 ..< 100 where coordinator.bluetoothState != .advertising {
            await Task.yield()
        }
        #expect(coordinator.bluetoothState == .advertising)
        #expect(coordinator.performRemoteAction(.home, for: 0))
        #expect(coordinator.performRemoteAction(.lock, for: 0))
        #expect(ble.sent == [.home, .lock])

        ble.sendResult = false
        #expect(!coordinator.performRemoteAction(.controlCenter, for: 0))
        #expect(!coordinator.performInput(.pointer(HIDPointerReport(x: 1, y: 2))))
        #expect(!coordinator.performInput(.keyboard(HIDKeyboardReport.stroke(modifiers: [], keys: [0x04]))))

        coordinator.restartBluetooth()
        #expect(ble.stopCount == 1)
        #expect(ble.startCount == 2)
        coordinator.shutdown()
        #expect(ble.stopCount == 2)
    }

    @Test func coordinatorForwardsPointerAndKeyboardInputToBLEHID() {
        let ble = FakeBLEHID()
        ble.state = .ready
        let coordinator = AirPlaySessionCoordinator(
            usbMonitor: USBDeviceMonitor(discovery: M4USBDiscovery(devices: [])),
            usbCaptureFactory: FakeUSBCaptureFactory(),
            bleHID: ble
        )
        let pointer = HIDPointerReport(buttons: [.left], x: 100, y: 200, wheel: 1)
        let stroke = HIDKeyboardReport.stroke(modifiers: [.leftShift], keys: [0x04])
        #expect(coordinator.performInput(.pointer(pointer)))
        #expect(coordinator.performInput(.keyboard(stroke)))
        #expect(ble.pointerReports == [pointer])
        #expect(ble.keyboardStrokes == [stroke])
        coordinator.shutdown()
    }
}
