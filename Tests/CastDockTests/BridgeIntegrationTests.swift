import Foundation
import Testing
@testable import CastDockCore

@MainActor
struct BridgeIntegrationTests {
    @Test func helperProcessConnectsBridgeAndReportsIdentity() async throws {
        let root = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("castdock-it-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = root.appendingPathComponent("fake-uxplay")
        let script = """
        #!/usr/bin/python3
        import os, socket, struct, sys, time

        path = sys.argv[sys.argv.index("-bridge-socket") + 1]
        try:
            os.unlink(path)
        except OSError:
            pass
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(path)
        server.listen(1)
        conn, _ = server.accept()

        def frame(message_type, sequence, payload):
            header = struct.pack(">IHHHHQI", 0x4D445558, 1, message_type, 0, 0, sequence, len(payload))
            return header + payload

        def string(value):
            data = value.encode("utf-8")
            return struct.pack(">I", len(data)) + data

        hello = struct.pack(">H", 1) + string("fake-uxplay")
        state = bytes([2]) + string("waiting for phone")
        identity = string("iPhone-Alex") + string("0xa4d1d2800b68")
        conn.sendall(frame(1, 1, hello))
        conn.sendall(frame(2, 2, state))
        conn.sendall(frame(7, 3, identity))

        try:
            while True:
                data = conn.recv(4096)
                if not data:
                    break
        except OSError:
            pass
        time.sleep(0.1)
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: helper,
            socketDirectory: root.appendingPathComponent("sockets", isDirectory: true)
        )
        manager.startSlot(id: 0)
        defer { manager.stopAll() }

        var matched = false
        for _ in 0 ..< 150 {
            if let slot = manager.slot(id: 0),
               slot.clientName == "iPhone-Alex",
               slot.clientDeviceID == "0xa4d1d2800b68",
               slot.phase == .advertising
            {
                matched = true
                break
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(matched)
    }

    @Test func reconnectsAfterBridgeDisconnectAndReceivesReplayedIdentity() async throws {
        let root = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("castdock-reconnect-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = root.appendingPathComponent("fake-uxplay-reconnect")
        let script = """
        #!/usr/bin/python3
        import os, socket, struct, sys, time

        path = sys.argv[sys.argv.index("-bridge-socket") + 1]
        try:
            os.unlink(path)
        except OSError:
            pass
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(path)
        server.listen(1)

        def frame(message_type, sequence, payload):
            header = struct.pack(">IHHHHQI", 0x4D445558, 1, message_type, 0, 0, sequence, len(payload))
            return header + payload

        def string(value):
            data = value.encode("utf-8")
            return struct.pack(">I", len(data)) + data

        def send_initial(conn, name):
            hello = struct.pack(">H", 1) + string("fake-uxplay")
            state = bytes([2]) + string("waiting for phone")
            identity = string(name) + string("0xa4d1d2800b68")
            conn.sendall(frame(1, 1, hello))
            conn.sendall(frame(2, 2, state))
            conn.sendall(frame(7, 3, identity))

        first, _ = server.accept()
        send_initial(first, "iPhone-Before")
        time.sleep(0.15)
        first.close()

        second, _ = server.accept()
        send_initial(second, "iPhone-After")
        try:
            while True:
                if not second.recv(4096):
                    break
        except OSError:
            pass
        time.sleep(0.1)
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: helper,
            socketDirectory: root.appendingPathComponent("sockets", isDirectory: true)
        )
        manager.startSlot(id: 0)
        defer { manager.stopAll() }

        var sawBefore = false
        var reconnected = false
        for _ in 0 ..< 400 {
            if let slot = manager.slot(id: 0) {
                if slot.clientName == "iPhone-Before" { sawBefore = true }
                if sawBefore, slot.clientName == "iPhone-After", slot.phase == .advertising {
                    reconnected = true
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(sawBefore)
        #expect(reconnected, "slot state: \(String(describing: manager.slot(id: 0)))")
    }
}
