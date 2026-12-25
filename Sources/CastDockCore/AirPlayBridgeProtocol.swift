import Foundation

// Local IPC protocol between CastDock and one UxPlay bridge helper process.
// All integers are big-endian. A frame is a 24-byte header followed by a payload.

public enum VideoCodec: UInt8, Equatable, Sendable {
    case h264 = 0
    case hevc = 1
}

public enum SlotPhase: UInt8, Equatable, Sendable {
    case idle = 0
    case starting = 1
    case advertising = 2
    case streaming = 3
    case stopped = 4
    case failed = 5
}

public enum BridgeProtocolError: Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedVersion(UInt16)
    case truncated
    case payloadTooLarge(Int)
    case invalidUTF8
    case invalidEnum(UInt8)
    case trailingBytes
}

public enum BridgeMessage: Equatable, Sendable {
    case hello(protocolVersion: UInt16, engineVersion: String)
    case state(phase: SlotPhase, detail: String)
    case videoConfig(width: UInt32, height: UInt32, codec: VideoCodec, extradata: Data)
    case videoFrame(presentationTime: Int64, isKeyframe: Bool, payload: Data)
    case audioConfig(sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16)
    case audioPCM(presentationTime: Int64, data: Data)
    case clientIdentity(name: String?, deviceID: String?)
    case heartbeat
    case log(level: UInt8, message: String)

    public var typeCode: UInt16 {
        switch self {
        case .hello: 1
        case .state: 2
        case .videoConfig: 3
        case .videoFrame: 4
        case .audioConfig: 5
        case .audioPCM: 6
        case .clientIdentity: 7
        case .heartbeat: 8
        case .log: 9
        }
    }
}

public struct BridgeFrameHeader: Equatable, Sendable {
    public let version: UInt16
    public let type: UInt16
    public let flags: UInt16
    public let sequence: UInt64
    public let payloadLength: UInt32

    public init(version: UInt16, type: UInt16, flags: UInt16 = 0, sequence: UInt64, payloadLength: UInt32) {
        self.version = version
        self.type = type
        self.flags = flags
        self.sequence = sequence
        self.payloadLength = payloadLength
    }
}

public enum BridgeCodec {
    public static let magic: UInt32 = 0x4D44_5558 // "MDUX"
    public static let protocolVersion: UInt16 = 1
    public static let headerSize = 24
    public static let maxPayloadLength = 32 * 1024 * 1024

    public static func encode(_ message: BridgeMessage, sequence: UInt64 = 0) -> Data {
        let payload = encodePayload(message)
        var writer = Writer()
        writer.writeUInt32(magic)
        writer.writeUInt16(protocolVersion)
        writer.writeUInt16(message.typeCode)
        writer.writeUInt16(0) // flags
        writer.writeUInt16(0) // reserved
        writer.writeUInt64(sequence)
        writer.writeUInt32(UInt32(payload.count))
        writer.data.append(payload)
        return writer.data
    }

    public static func decodeHeader(_ data: Data) throws -> BridgeFrameHeader {
        guard data.count >= headerSize else { throw BridgeProtocolError.truncated }
        var reader = Reader(data: data)
        let magic = try reader.readUInt32()
        guard magic == Self.magic else { throw BridgeProtocolError.invalidMagic }
        let version = try reader.readUInt16()
        guard version == protocolVersion else { throw BridgeProtocolError.unsupportedVersion(version) }
        let type = try reader.readUInt16()
        let flags = try reader.readUInt16()
        _ = try reader.readUInt16()
        let sequence = try reader.readUInt64()
        let payloadLength = try reader.readUInt32()
        guard Int(payloadLength) <= maxPayloadLength else {
            throw BridgeProtocolError.payloadTooLarge(Int(payloadLength))
        }
        return BridgeFrameHeader(
            version: version,
            type: type,
            flags: flags,
            sequence: sequence,
            payloadLength: payloadLength
        )
    }

    public static func decodePayload(type: UInt16, payload: Data) throws -> BridgeMessage {
        var reader = Reader(data: payload)
        let message: BridgeMessage
        switch type {
        case 1:
            let version = try reader.readUInt16()
            let engineVersion = try reader.readString()
            message = .hello(protocolVersion: version, engineVersion: engineVersion)

        case 2:
            let rawPhase = try reader.readUInt8()
            guard let phase = SlotPhase(rawValue: rawPhase) else {
                throw BridgeProtocolError.invalidEnum(rawPhase)
            }
            message = .state(phase: phase, detail: try reader.readString())

        case 3:
            let width = try reader.readUInt32()
            let height = try reader.readUInt32()
            let rawCodec = try reader.readUInt8()
            guard let codec = VideoCodec(rawValue: rawCodec) else {
                throw BridgeProtocolError.invalidEnum(rawCodec)
            }
            let extradata = try reader.readData()
            message = .videoConfig(width: width, height: height, codec: codec, extradata: extradata)

        case 4:
            let pts = try reader.readInt64()
            let flag = try reader.readUInt8()
            message = .videoFrame(
                presentationTime: pts,
                isKeyframe: flag != 0,
                payload: try reader.readData()
            )

        case 5:
            message = .audioConfig(
                sampleRate: try reader.readUInt32(),
                channels: try reader.readUInt16(),
                bitsPerSample: try reader.readUInt16()
            )

        case 6:
            let pts = try reader.readInt64()
            message = .audioPCM(presentationTime: pts, data: try reader.readData())

        case 7:
            message = .clientIdentity(
                name: try reader.readOptionalString(),
                deviceID: try reader.readOptionalString()
            )

        case 8:
            message = .heartbeat

        case 9:
            let level = try reader.readUInt8()
            message = .log(level: level, message: try reader.readString())

        default:
            throw BridgeProtocolError.invalidEnum(UInt8(truncatingIfNeeded: type))
        }

        guard reader.isAtEnd else { throw BridgeProtocolError.trailingBytes }
        return message
    }

    public static func encodePayload(_ message: BridgeMessage) -> Data {
        var writer = Writer()
        switch message {
        case let .hello(version, engineVersion):
            writer.writeUInt16(version)
            writer.writeString(engineVersion)

        case let .state(phase, detail):
            writer.writeUInt8(phase.rawValue)
            writer.writeString(detail)

        case let .videoConfig(width, height, codec, extradata):
            writer.writeUInt32(width)
            writer.writeUInt32(height)
            writer.writeUInt8(codec.rawValue)
            writer.writeData(extradata)

        case let .videoFrame(presentationTime, isKeyframe, payload):
            writer.writeInt64(presentationTime)
            writer.writeUInt8(isKeyframe ? 1 : 0)
            writer.writeData(payload)

        case let .audioConfig(sampleRate, channels, bitsPerSample):
            writer.writeUInt32(sampleRate)
            writer.writeUInt16(channels)
            writer.writeUInt16(bitsPerSample)

        case let .audioPCM(presentationTime, data):
            writer.writeInt64(presentationTime)
            writer.writeData(data)

        case let .clientIdentity(name, deviceID):
            writer.writeOptionalString(name)
            writer.writeOptionalString(deviceID)

        case .heartbeat:
            break

        case let .log(level, message):
            writer.writeUInt8(level)
            writer.writeString(message)
        }
        return writer.data
    }
}

/// Incremental decoder for a byte stream carrying multiple bridge frames.
public struct BridgeStreamDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) throws -> [BridgeMessage] {
        buffer.append(data)
        var messages: [BridgeMessage] = []
        while buffer.count >= BridgeCodec.headerSize {
            let header = try BridgeCodec.decodeHeader(buffer)
            let total = BridgeCodec.headerSize + Int(header.payloadLength)
            guard buffer.count >= total else { break }
            let payload = buffer.subdata(in: BridgeCodec.headerSize ..< total)
            buffer.removeSubrange(0 ..< total)
            messages.append(try BridgeCodec.decodePayload(type: header.type, payload: payload))
        }
        return messages
    }

    public var bufferedByteCount: Int { buffer.count }
}

private struct Writer {
    var data = Data()

    mutating func writeUInt8(_ value: UInt8) { data.append(value) }
    mutating func writeUInt16(_ value: UInt16) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
    mutating func writeUInt32(_ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
    mutating func writeUInt64(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> UInt64(shift)) & 0xFF))
        }
    }
    mutating func writeInt64(_ value: Int64) {
        writeUInt64(UInt64(bitPattern: value))
    }
    mutating func writeData(_ value: Data) {
        writeUInt32(UInt32(value.count))
        data.append(value)
    }
    mutating func writeString(_ value: String) {
        writeData(Data(value.utf8))
    }
    mutating func writeOptionalString(_ value: String?) {
        guard let value else {
            writeUInt32(0xFFFF_FFFF)
            return
        }
        writeString(value)
    }
}

private struct Reader {
    let data: Data
    private(set) var offset = 0

    init(data: Data) { self.data = data }

    var isAtEnd: Bool { offset == data.count }

    private mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else { throw BridgeProtocolError.truncated }
        defer { offset += count }
        return data.subdata(in: offset ..< offset + count)
    }

    mutating func readUInt8() throws -> UInt8 {
        guard let byte = try take(1).first else { throw BridgeProtocolError.truncated }
        return byte
    }

    mutating func readUInt16() throws -> UInt16 {
        let bytes = [UInt8](try take(2))
        return UInt16(bytes[0]) << 8 | UInt16(bytes[1])
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = [UInt8](try take(4))
        return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
    }

    mutating func readUInt64() throws -> UInt64 {
        let bytes = [UInt8](try take(8))
        var value: UInt64 = 0
        for byte in bytes { value = (value << 8) | UInt64(byte) }
        return value
    }

    mutating func readInt64() throws -> Int64 {
        Int64(bitPattern: try readUInt64())
    }

    mutating func readData() throws -> Data {
        let length = Int(try readUInt32())
        guard length <= BridgeCodec.maxPayloadLength else {
            throw BridgeProtocolError.payloadTooLarge(length)
        }
        return try take(length)
    }

    mutating func readString() throws -> String {
        guard let value = String(data: try readData(), encoding: .utf8) else {
            throw BridgeProtocolError.invalidUTF8
        }
        return value
    }

    mutating func readOptionalString() throws -> String? {
        let length = try readUInt32()
        if length == 0xFFFF_FFFF { return nil }
        guard Int(length) <= BridgeCodec.maxPayloadLength else {
            throw BridgeProtocolError.payloadTooLarge(Int(length))
        }
        guard let value = String(data: try take(Int(length)), encoding: .utf8) else {
            throw BridgeProtocolError.invalidUTF8
        }
        return value
    }
}
