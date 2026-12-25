import Darwin
import Foundation
import Testing
@testable import CastDockCore

private final class MessageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [BridgeMessage] = []
    private var disconnected = false

    func append(_ message: BridgeMessage) {
        lock.lock()
        values.append(message)
        lock.unlock()
    }

    func markDisconnected() {
        lock.lock()
        disconnected = true
        lock.unlock()
    }

    var messages: [BridgeMessage] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    var isDisconnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return disconnected
    }
}

private struct UnixSocketServer {
    let path: String
    let listenFD: Int32

    init(path: String) throws {
        self.path = path
        try? FileManager.default.removeItem(atPath: path)
        listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw NSError(domain: "test", code: 1) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: bytes.count) { destination in
                for (index, byte) in bytes.enumerated() {
                    destination[index] = byte
                }
            }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(listenFD, 4) == 0 else {
            Darwin.close(listenFD)
            throw NSError(domain: "test", code: 2)
        }
    }

    func accept(timeout: TimeInterval = 2) throws -> Int32 {
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(listenFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { throw NSError(domain: "test", code: 3) }
        var clientTimeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &clientTimeout, socklen_t(MemoryLayout<timeval>.size))
        return client
    }

    func close() {
        Darwin.close(listenFD)
        try? FileManager.default.removeItem(atPath: path)
    }
}

struct BridgeClientTests {
    @Test func connectsReceivesFramesAndSendsMessages() throws {
        let path = "/tmp/castdock-test-\(UUID().uuidString).sock"
        let server = try UnixSocketServer(path: path)
        defer { server.close() }

        let box = MessageBox()
        let client = BridgeClient(socketPath: path)
        client.onMessage = { box.append($0) }
        client.onDisconnect = { box.markDisconnected() }

        try client.connect(timeout: 1.0)
        let accepted = try server.accept()

        let outgoing = BridgeCodec.encode(.hello(protocolVersion: 1, engineVersion: "uxplay-test"), sequence: 7)
        outgoing.withUnsafeBytes { raw in
            _ = Darwin.send(accepted, raw.baseAddress, raw.count, 0)
        }

        var received = false
        for _ in 0 ..< 100 {
            if box.messages.first == .hello(protocolVersion: 1, engineVersion: "uxplay-test") {
                received = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(received)

        client.send(.state(phase: .streaming, detail: "镜像中"))
        var incoming = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        for _ in 0 ..< 100 {
            let count = Darwin.recv(accepted, &buffer, buffer.count, 0)
            if count > 0 {
                incoming.append(contentsOf: buffer.prefix(count))
                if incoming.count >= BridgeCodec.headerSize {
                    let header = try BridgeCodec.decodeHeader(incoming)
                    if incoming.count >= BridgeCodec.headerSize + Int(header.payloadLength) {
                        let payload = incoming.subdata(in: BridgeCodec.headerSize ..< (BridgeCodec.headerSize + Int(header.payloadLength)))
                        let message = try BridgeCodec.decodePayload(type: header.type, payload: payload)
                        #expect(message == .state(phase: .streaming, detail: "镜像中"))
                        break
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(!incoming.isEmpty)

        client.close()
        Darwin.close(accepted)
    }

    @Test func connectToMissingSocketFails() {
        let client = BridgeClient(socketPath: "/tmp/castdock-no-such-\(UUID().uuidString).sock")
        #expect(throws: BridgeClientError.self) {
            try client.connect(timeout: 0.12)
        }
    }
}
