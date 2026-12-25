import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import CastDockCore
@testable import CastDockUI

struct HIDPointerReportTests {
    @Test func pointerReportEncodesButtonsLittleEndianAxesAndWheel() {
        let report = HIDPointerReport(
            buttons: [.left],
            x: 0x1234,
            y: 0x2BCD,
            wheel: -1
        )
        #expect(report.reportData == Data([0x01, 0x34, 0x12, 0xCD, 0x2B, 0xFF]))
        #expect(report.reportData.count == HIDPointerReport.reportLength)
        #expect(HIDPointerReport.descriptor.contains(0x38))

        let clamped = HIDPointerReport(x: 65_000, y: 40_000, wheel: 127)
        #expect(clamped.x == HIDPointerReport.axisMax)
        #expect(clamped.y == HIDPointerReport.axisMax)
        #expect(clamped.reportData == Data([0x00, 0xFF, 0x7F, 0xFF, 0x7F, 0x7F]))
    }

    @Test func pointerEncoderTracksPressMoveReleaseAndReset() {
        var encoder = HIDPointerInputEncoder()
        let down = encoder.press(.left, at: NormalizedInputPoint(x: 0.25, y: 0.5))
        #expect(down.buttons == .left)
        #expect(down.x == 8192)
        #expect(down.y == 16384)

        let drag = encoder.move(to: NormalizedInputPoint(x: 0.5, y: 1.0))
        #expect(drag.buttons == .left)
        #expect(drag.x == 16384)
        #expect(drag.y == 32767)

        let up = encoder.release(.left, at: NormalizedInputPoint(x: 0.5, y: 1.0))
        #expect(up.buttons.isEmpty)
        #expect(encoder.buttons.isEmpty)

        encoder.reset()
        #expect(encoder.location == .center)
        #expect(encoder.buttons.isEmpty)
    }

    @Test func pointerEncoderAccumulatesPreciseAndLineScrollSteps() {
        var encoder = HIDPointerInputEncoder()
        let point = NormalizedInputPoint(x: 0.5, y: 0.5)

        #expect(encoder.scroll(deltaY: 10, precise: true, at: point) == nil)
        #expect(encoder.scroll(deltaY: 10, precise: true, at: point) == nil)
        let firstStep = encoder.scroll(deltaY: 4, precise: true, at: point)
        #expect(firstStep?.wheel == 1)
        #expect(firstStep?.buttons.isEmpty == true)

        let reverse = encoder.scroll(deltaY: -48, precise: true, at: point)
        #expect(reverse?.wheel == -2)

        var lineEncoder = HIDPointerInputEncoder()
        let lineStep = lineEncoder.scroll(deltaY: 2, precise: false, at: point)
        #expect(lineStep?.wheel == 2)
        #expect(lineEncoder.scroll(deltaY: -1, precise: false, at: point)?.wheel == -1)
    }
}

struct PointerGeometryTests {
    @Test func wideViewPillarboxesAndMapsTopLeftOrigin() throws {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 400)
        let content = CGSize(width: 128, height: 96) // 4:3 inside 16:10 view
        let rect = try #require(PointerInputGeometry.contentRect(contentSize: content, in: bounds))
        #expect(abs(rect.width - 533.333) < 0.01)
        #expect(rect.height == 400)
        #expect(abs(rect.minX - 53.333) < 0.01)
        #expect(rect.minY == 0)

        let topLeft = try #require(PointerInputGeometry.normalizedPoint(
            viewPoint: CGPoint(x: rect.minX, y: rect.maxY),
            in: bounds,
            contentSize: content
        ))
        #expect(abs(topLeft.x) < 0.0001)
        #expect(abs(topLeft.y) < 0.0001)

        let bottomRight = try #require(PointerInputGeometry.normalizedPoint(
            viewPoint: CGPoint(x: rect.maxX, y: rect.minY),
            in: bounds,
            contentSize: content
        ))
        #expect(abs(bottomRight.x - 1) < 0.0001)
        #expect(abs(bottomRight.y - 1) < 0.0001)

        #expect(PointerInputGeometry.normalizedPoint(
            viewPoint: CGPoint(x: 10, y: 200),
            in: bounds,
            contentSize: content
        ) == nil)
        let clamped = try #require(PointerInputGeometry.clampedNormalizedPoint(
            viewPoint: CGPoint(x: 10, y: 200),
            in: bounds,
            contentSize: content
        ))
        #expect(clamped.x == 0)
        #expect(abs(clamped.y - 0.5) < 0.0001)
    }

    @Test func tallViewLetterboxesTopAndBottom() throws {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 400)
        let content = CGSize(width: 160, height: 90) // 16:9 inside 16:10 view
        let rect = try #require(PointerInputGeometry.contentRect(contentSize: content, in: bounds))
        #expect(rect.width == 640)
        #expect(abs(rect.height - 360) < 0.01)
        #expect(abs(rect.minY - 20) < 0.01)

        #expect(PointerInputGeometry.normalizedPoint(
            viewPoint: CGPoint(x: 320, y: 390),
            in: bounds,
            contentSize: content
        ) == nil)
        let center = try #require(PointerInputGeometry.normalizedPoint(
            viewPoint: CGPoint(x: 320, y: 200),
            in: bounds,
            contentSize: content
        ))
        #expect(abs(center.x - 0.5) < 0.0001)
        #expect(abs(center.y - 0.5) < 0.0001)

        #expect(PointerInputGeometry.contentRect(contentSize: .zero, in: bounds) == nil)
    }
}

struct HIDKeyboardUsageTests {
    @Test func mapsCharactersAndPhysicalKeysToHIDUsages() {
        #expect(HIDKeyboardUsage.usage(forCharacter: "a") == 0x04)
        #expect(HIDKeyboardUsage.usage(forCharacter: "A") == 0x04)
        #expect(HIDKeyboardUsage.usage(forCharacters: "z") == 0x1D)
        #expect(HIDKeyboardUsage.usage(forCharacter: "1") == 0x1E)
        #expect(HIDKeyboardUsage.usage(forCharacter: "!") == 0x1E)
        #expect(HIDKeyboardUsage.usage(forCharacter: "0") == 0x27)
        #expect(HIDKeyboardUsage.usage(forCharacter: ")") == 0x27)
        #expect(HIDKeyboardUsage.usage(forCharacter: "?") == 0x38)
        #expect(HIDKeyboardUsage.usage(forCharacter: " ") == 0x2C)
        #expect(HIDKeyboardUsage.usage(forCharacter: "，") == nil)

        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 36, characters: "\r") == 0x28)
        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 53, characters: "\u{1B}") == 0x29)
        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 51, characters: "\u{7F}") == 0x2A)
        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 48, characters: "\t") == 0x2B)
        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 123, characters: "\u{F702}") == 0x50)
        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 126, characters: "\u{F700}") == 0x52)
        // Option-modified letters fall back to the physical US key position.
        #expect(HIDKeyboardUsage.usage(forMacKeyCode: 0, characters: "å") == 0x04)
    }

    @MainActor
    @Test func macKeyboardInputBuildsStrokesAndSkipsCommandShortcuts() throws {
        let plain = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ))
        let stroke = try #require(MacKeyboardInput.stroke(for: plain))
        #expect(stroke.press == Data([0x00, 0x00, 0x04, 0, 0, 0, 0, 0]))
        #expect(stroke.release == Data(repeating: 0, count: 8))

        let shifted = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "!",
            charactersIgnoringModifiers: "!",
            isARepeat: false,
            keyCode: 18
        ))
        let shiftedStroke = try #require(MacKeyboardInput.stroke(for: shifted))
        #expect(shiftedStroke.press[0] == HIDModifiers.leftShift.rawValue)
        #expect(shiftedStroke.press[2] == 0x1E)

        let command = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ))
        #expect(MacKeyboardInput.stroke(for: command) == nil)
    }
}

@MainActor
struct MirrorVideoInputUITests {
    private func makeController(
        onInput: @escaping (MirrorWindowInput) -> Bool
    ) throws -> (MirrorVideoWindowController, CVPixelBuffer) {
        let controller = MirrorVideoWindowController(title: "Slot 1", onInput: onInput)
        let buffer = try #require(SyntheticVideoFactory.makeBGRA(width: 128, height: 96))
        controller.present(pixelBuffer: buffer)
        // Override the automatic video fit with a smaller window so the tests
        // exercise letterbox hit-testing and absolute report coordinates.
        controller.window.setFrame(NSRect(x: 0, y: 0, width: 640, height: 452), display: false)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.videoView.layoutSubtreeIfNeeded()
        return (controller, buffer)
    }

    private func viewPoint(
        normalizedX: CGFloat,
        normalizedY: CGFloat,
        in controller: MirrorVideoWindowController
    ) throws -> CGPoint {
        let view = controller.videoView
        let rect = try #require(PointerInputGeometry.contentRect(contentSize: view.contentSize, in: view.bounds))
        return CGPoint(
            x: rect.minX + rect.width * normalizedX,
            y: rect.maxY - rect.height * normalizedY
        )
    }

    private func mouseEvent(
        _ type: NSEvent.EventType,
        at windowPoint: NSPoint,
        window: NSWindow
    ) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    @Test func clickDragAndReleaseSequenceMoveSettlePressDragRelease() async throws {
        var inputs: [MirrorWindowInput] = []
        let (controller, _) = try makeController { input in
            inputs.append(input)
            return true
        }
        defer { controller.close() }
        let view = controller.videoView
        view.pointerSettleDelay = 0.01

        let downViewPoint = try viewPoint(normalizedX: 0.25, normalizedY: 0.75, in: controller)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: view.convert(downViewPoint, to: nil), window: controller.window))
        #expect(controller.window.firstResponder === view)

        // 1. Positioning hover report is sent immediately without buttons.
        let firstInput = try #require(inputs.first)
        guard case let .pointer(hover) = firstInput else {
            Issue.record("expected hover pointer report")
            return
        }
        #expect(hover.buttons.isEmpty)
        #expect(abs(Int(hover.x) - 8192) <= 1)
        #expect(abs(Int(hover.y) - 24575) <= 1)

        // 2. Press report arrives only after the settle delay, at the same point.
        for _ in 0 ..< 100 where inputs.count < 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(inputs.count == 2)
        let secondInput = try #require(inputs.last)
        guard case let .pointer(press) = secondInput else {
            Issue.record("expected press pointer report")
            return
        }
        #expect(press.buttons == .left)
        #expect(press.x == hover.x)
        #expect(press.y == hover.y)

        // 3. Dragging sends absolute moves with the left button held.
        let dragViewPoint = try viewPoint(normalizedX: 0.5, normalizedY: 0.25, in: controller)
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: view.convert(dragViewPoint, to: nil), window: controller.window))
        let thirdInput = try #require(inputs.last)
        guard case let .pointer(drag) = thirdInput else {
            Issue.record("expected pointer drag report")
            return
        }
        #expect(drag.buttons == .left)
        #expect(abs(Int(drag.x) - 16384) <= 1)
        #expect(abs(Int(drag.y) - 8192) <= 1)

        // 4. Release clears the button at the drag end position.
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: view.convert(dragViewPoint, to: nil), window: controller.window))
        let fourthInput = try #require(inputs.last)
        guard case let .pointer(up) = fourthInput else {
            Issue.record("expected pointer release report")
            return
        }
        #expect(up.buttons.isEmpty)
        #expect(up.x == drag.x)
        #expect(up.y == drag.y)
        #expect(inputs.count == 4)
    }

    @Test func windowHitTestingRoutesClicksToMirrorVideoView() async throws {
        var inputs: [MirrorWindowInput] = []
        let (controller, _) = try makeController { input in
            inputs.append(input)
            return true
        }
        defer { controller.close() }
        let view = controller.videoView
        view.pointerSettleDelay = 0.01
        controller.window.orderFrontRegardless()
        controller.window.makeKey()

        let viewPoint = try viewPoint(normalizedX: 0.5, normalizedY: 0.5, in: controller)
        let windowPoint = view.convert(viewPoint, to: nil)
        let hit = controller.window.contentView?.hitTest(windowPoint)
        #expect(hit === view || hit?.isDescendant(of: view) == true, "hitTest returned \(String(describing: hit))")

        // Dispatch through NSWindow rather than calling the view directly.
        controller.window.sendEvent(mouseEvent(.leftMouseDown, at: windowPoint, window: controller.window))
        for _ in 0 ..< 100 where inputs.count < 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        controller.window.sendEvent(mouseEvent(.leftMouseUp, at: windowPoint, window: controller.window))
        #expect(inputs.count == 3)
        #expect(controller.window.firstResponder === view)
    }

    @Test func quickClickStillProducesPressAndReleaseAfterSettle() async throws {
        var inputs: [MirrorWindowInput] = []
        let (controller, _) = try makeController { input in
            inputs.append(input)
            return true
        }
        defer { controller.close() }
        let view = controller.videoView
        view.pointerSettleDelay = 0.02
        view.clickHoldDuration = 0.01

        let point = view.convert(try viewPoint(normalizedX: 0.5, normalizedY: 0.5, in: controller), to: nil)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: point, window: controller.window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: point, window: controller.window))

        for _ in 0 ..< 200 where inputs.count < 3 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(inputs.count == 3)
        let pointerInputs: [HIDPointerReport] = inputs.compactMap {
            if case let .pointer(report) = $0 { return report }
            return nil
        }
        #expect(pointerInputs.count == 3)
        #expect(pointerInputs[0].buttons.isEmpty)
        #expect(pointerInputs[1].buttons == .left)
        #expect(pointerInputs[2].buttons.isEmpty)
        #expect(pointerInputs[0].x == pointerInputs[1].x)
        #expect(pointerInputs[1].x == pointerInputs[2].x)
    }

    @Test func letterboxClicksAreIgnoredAndDragsClampToVideoEdge() async throws {
        var inputs: [MirrorWindowInput] = []
        let (controller, _) = try makeController { input in
            inputs.append(input)
            return true
        }
        defer { controller.close() }
        let view = controller.videoView
        view.pointerSettleDelay = 0.01
        let rect = try #require(PointerInputGeometry.contentRect(contentSize: view.contentSize, in: view.bounds))
        #expect(rect.minX > 12)

        let barPoint = view.convert(CGPoint(x: rect.minX - 10, y: rect.midY), to: nil)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: barPoint, window: controller.window))
        #expect(inputs.isEmpty)

        let centerViewPoint = try viewPoint(normalizedX: 0.5, normalizedY: 0.5, in: controller)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: view.convert(centerViewPoint, to: nil), window: controller.window))
        #expect(inputs.count == 1) // hover report
        for _ in 0 ..< 100 where inputs.count < 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(inputs.count == 2)

        let outsideLeft = view.convert(CGPoint(x: 0, y: rect.midY), to: nil)
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: outsideLeft, window: controller.window))
        let lastInput = try #require(inputs.last)
        guard case let .pointer(clamped) = lastInput else {
            Issue.record("expected clamped pointer report")
            return
        }
        #expect(clamped.buttons == .left)
        #expect(clamped.x == 0)
        #expect(abs(Int(clamped.y) - 16384) <= 1)
    }

    @Test func scrollWheelConvertsTrackpadPixelsToDiscreteWheelSteps() throws {
        var wheelReports: [HIDPointerReport] = []
        let (controller, _) = try makeController { input in
            if case let .pointer(report) = input, report.wheel != 0 {
                wheelReports.append(report)
            }
            return true
        }
        defer { controller.close() }
        let view = controller.videoView
        let center = try viewPoint(normalizedX: 0.5, normalizedY: 0.5, in: controller)

        view.handleScroll(deltaY: 10, precise: true, at: center)
        view.handleScroll(deltaY: 10, precise: true, at: center)
        #expect(wheelReports.isEmpty)
        view.handleScroll(deltaY: 4, precise: true, at: center)
        let firstStep = try #require(wheelReports.last)
        #expect(firstStep.wheel == 1)
        #expect(firstStep.buttons.isEmpty)
        #expect(abs(Int(firstStep.x) - 16384) <= 1)

        view.handleScroll(deltaY: -48, precise: true, at: center)
        let reverse = try #require(wheelReports.last)
        #expect(reverse.wheel == -2)
    }

    @Test func keyEventsBecomeKeyboardHIDStrokes() throws {
        var inputs: [MirrorWindowInput] = []
        let (controller, _) = try makeController { input in
            inputs.append(input)
            return true
        }
        defer { controller.close() }
        let view = controller.videoView

        let letter = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: controller.window.windowNumber,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ))
        view.keyDown(with: letter)
        guard case let .keyboard(stroke) = try #require(inputs.last) else {
            Issue.record("expected keyboard stroke")
            return
        }
        #expect(stroke.press == Data([0x00, 0x00, 0x04, 0, 0, 0, 0, 0]))
        #expect(stroke.release == Data(repeating: 0, count: 8))

        let arrow = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: controller.window.windowNumber,
            context: nil,
            characters: "\u{F702}",
            charactersIgnoringModifiers: "\u{F702}",
            isARepeat: false,
            keyCode: 123
        ))
        view.keyDown(with: arrow)
        guard case let .keyboard(arrowStroke) = try #require(inputs.last) else {
            Issue.record("expected arrow keyboard stroke")
            return
        }
        #expect(arrowStroke.press[2] == HIDKeyboardUsage.leftArrow)
    }

    @Test func rejectedPointerInputShowsBluetoothHintAndStopsDrag() throws {
        var callCount = 0
        let (controller, _) = try makeController { _ in
            callCount += 1
            return false
        }
        defer { controller.close() }
        let view = controller.videoView
        let point = view.convert(try viewPoint(normalizedX: 0.5, normalizedY: 0.5, in: controller), to: nil)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: point, window: controller.window))
        #expect(callCount == 1)
        #expect(controller.headerView.subtitleLabel.stringValue.contains("蓝牙 HID 尚未接入"))

        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: point, window: controller.window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: point, window: controller.window))
        #expect(callCount == 1)
    }

    @Test func coordinatorRoutesMirrorWindowInputToBLEHID() async throws {
        let ble = FakeBLEHID()
        ble.state = .ready
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-input-tests")
        )
        let coordinator = AirPlaySessionCoordinator(
            usbMonitor: USBDeviceMonitor(discovery: M4USBDiscovery(devices: [])),
            usbCaptureFactory: FakeUSBCaptureFactory(),
            bleHID: ble
        )
        coordinator.attach(to: manager)
        manager.onBridgeMessage?(0, .videoConfig(width: 128, height: 96, codec: .h264, extradata: Data()))
        var created: MirrorVideoWindowController?
        for _ in 0 ..< 100 where created == nil {
            created = coordinator.windowController(forSlotID: 0)
            if created == nil {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        let controller = try #require(created)
        let buffer = try #require(SyntheticVideoFactory.makeBGRA(width: 128, height: 96))
        controller.present(pixelBuffer: buffer)
        controller.window.setFrame(NSRect(x: 0, y: 0, width: 640, height: 452), display: false)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.videoView.layoutSubtreeIfNeeded()

        let view = controller.videoView
        view.pointerSettleDelay = 0.01
        let rect = try #require(PointerInputGeometry.contentRect(contentSize: view.contentSize, in: view.bounds))
        let viewPoint = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.25)
        let windowPoint = view.convert(viewPoint, to: nil)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: windowPoint, window: controller.window))
        for _ in 0 ..< 100 where ble.pointerReports.count < 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(ble.pointerReports.count == 2)
        #expect(ble.pointerReports.first?.buttons == [])
        #expect(ble.pointerReports.last?.buttons == .left)
        #expect(ble.pointerReports.first?.x == 16384)
        #expect(ble.pointerReports.first?.y == 24575)
        #expect(ble.pointerReports.last?.x == 16384)
        #expect(ble.pointerReports.last?.y == 24575)

        view.mouseUp(with: mouseEvent(.leftMouseUp, at: windowPoint, window: controller.window))
        #expect(ble.pointerReports.count == 3)
        #expect(ble.pointerReports.last?.buttons == [])
        #expect(ble.pointerReports.last?.x == 16384)
        #expect(ble.pointerReports.last?.y == 24575)

        ble.sendResult = false
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: windowPoint, window: controller.window))
        #expect(ble.pointerReports.count == 3)
        #expect(controller.headerView.subtitleLabel.stringValue.contains("蓝牙 HID 尚未接入"))
        coordinator.shutdown()
    }
}
