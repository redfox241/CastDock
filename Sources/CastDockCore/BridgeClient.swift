import Darwin
import Foundation

public enum BridgeClientError: Error, Equatable, Sendable {
    case socketCreateFailed(Int32)
    case pathTooLong
    case connectFailed(Int32)
    case sendFailed(Int32)
    case notConnected
}

/// Native client for the local bridge socket exposed by a patched UxPlay helper.
/// Reads framed BridgeMessage values on a dedicated queue and sends encoded frames
/// in order on a serial write queue.
public final class BridgeClient: @unchecked Sendable {
    public let socketPath: String

    private let queue = DispatchQueue(label: "com.castdock.bridge.client.read", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "com.castdock.bridge.client.write", qos: .userInteractive)
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var decoder = BridgeStreamDecoder()
    private var sequence: UInt64 = 0
    private var closed = false

    /// Called on the read queue for each complete bridge message.
    public var onMessage: (@Sendable (BridgeMessage) -> Void)?
    /// Called on the read queue when the helper closes the socket or a read error occurs.
    public var onDisconnect: (@Sendable () -> Void)?

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    deinit {
        close()
    }

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fd >= 0 && !closed
    }

    /// Connects to the helper's Unix domain socket, retrying until `timeout` expires.
    public func connect(timeout: TimeInterval = 2.0) throws {
        let bytes = Array(socketPath.utf8CString)
        guard bytes.count <= MemoryLayout<sockaddr_un>.size else {
            throw BridgeClientError.pathTooLong
        }

        let deadline = Date().addingTimeInterval(timeout)
        var lastErrno: Int32 = 0
        while Date() < deadline {
            let candidate = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard candidate >= 0 else {
                throw BridgeClientError.socketCreateFailed(errno)
            }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: bytes.count) { destination in
                    for (index, byte) in bytes.enumerated() {
                        destination[index] = byte
                    }
                }
            }
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let result = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(candidate, $0, length)
                }
            }

            if result == 0 {
                var noSigPipe: Int32 = 1
                setsockopt(
                    candidate,
                    SOL_SOCKET,
                    SO_NOSIGPIPE,
                    &noSigPipe,
                    socklen_t(MemoryLayout<Int32>.size)
                )
                let flags = fcntl(candidate, F_GETFL, 0)
                if flags >= 0 {
                    _ = fcntl(candidate, F_SETFL, flags | O_NONBLOCK)
                }
                install(candidate)
                return
            }

            lastErrno = errno
            Darwin.close(candidate)
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw BridgeClientError.connectFailed(lastErrno)
    }

    /// Encodes and writes a message. Writes are serialized to preserve frame boundaries.
    public func send(_ message: BridgeMessage) {
        lock.lock()
        guard fd >= 0, !closed else {
            lock.unlock()
            return
        }
        sequence &+= 1
        let data = BridgeCodec.encode(message, sequence: sequence)
        let currentFD = fd
        lock.unlock()

        writeQueue.async { [weak self] in
            self?.writeAll(data, to: currentFD)
        }
    }

    public func close() {
        lock.lock()
        let currentFD = fd
        fd = -1
        closed = true
        let currentSource = source
        source = nil
        lock.unlock()

        currentSource?.cancel()
        if currentFD >= 0 {
            Darwin.shutdown(currentFD, SHUT_RDWR)
            Darwin.close(currentFD)
        }
    }

    private func install(_ descriptor: Int32) {
        lock.lock()
        fd = descriptor
        closed = false
        decoder = BridgeStreamDecoder()
        lock.unlock()

        let readSource = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        readSource.setEventHandler { [weak self] in
            self?.readAvailable()
        }
        readSource.setCancelHandler {}
        lock.lock()
        source = readSource
        lock.unlock()
        readSource.resume()
    }

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            lock.lock()
            let descriptor = fd
            let isClosed = closed
            lock.unlock()
            guard descriptor >= 0, !isClosed else { return }

            let received = Darwin.recv(descriptor, &buffer, buffer.count, 0)
            if received > 0 {
                let data = Data(buffer.prefix(Int(received)))
                lock.lock()
                let messages: [BridgeMessage]
                do {
                    messages = try decoder.append(data)
                } catch {
                    messages = []
                }
                lock.unlock()
                for message in messages {
                    onMessage?(message)
                }
                continue
            }
            if received == 0 {
                notifyDisconnected(descriptor: descriptor)
                return
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            }
            notifyDisconnected(descriptor: descriptor)
            return
        }
    }

    private func notifyDisconnected(descriptor: Int32) {
        lock.lock()
        let shouldNotify = fd == descriptor && !closed
        if shouldNotify {
            fd = -1
            source?.cancel()
            source = nil
            Darwin.close(descriptor)
        }
        lock.unlock()
        if shouldNotify {
            onDisconnect?()
        }
    }

    private func writeAll(_ data: Data, to descriptor: Int32) {
        guard descriptor >= 0 else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let result = Darwin.send(descriptor, base.advanced(by: sent), raw.count - sent, 0)
                if result > 0 {
                    sent += result
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    usleep(1000)
                } else {
                    return
                }
            }
        }
    }
}
