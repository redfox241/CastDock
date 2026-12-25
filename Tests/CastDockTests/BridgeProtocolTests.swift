import Foundation
import Testing
@testable import CastDockCore

struct BridgeProtocolTests {
    @Test func roundTripsEveryMessageType() throws {
        let messages: [BridgeMessage] = [
            .hello(protocolVersion: 1, engineVersion: "UxPlay-test"),
            .state(phase: .streaming, detail: "镜像中"),
            .videoConfig(
                width: 1920,
                height: 1080,
                codec: .h264,
                extradata: Data([0x01, 0x42, 0x00, 0x1E])
            ),
            .videoFrame(
                presentationTime: 123_456_789,
                isKeyframe: true,
                payload: Data(repeating: 0xAB, count: 4096)
            ),
            .audioConfig(sampleRate: 44100, channels: 2, bitsPerSample: 16),
            .audioPCM(presentationTime: -42, data: Data(repeating: 0x10, count: 2048)),
            .clientIdentity(name: "iPhone-Alex", deviceID: "0xa4d1d2800b68"),
            .clientIdentity(name: nil, deviceID: nil),
            .heartbeat,
            .log(level: 2, message: "bridge connected"),
        ]

        for (index, message) in messages.enumerated() {
            let data = BridgeCodec.encode(message, sequence: UInt64(index + 1))
            let header = try BridgeCodec.decodeHeader(data)
            #expect(header.sequence == UInt64(index + 1))
            #expect(header.type == message.typeCode)
            #expect(header.payloadLength == data.count - BridgeCodec.headerSize)
            let payload = data.subdata(in: BridgeCodec.headerSize ..< data.count)
            let decoded = try BridgeCodec.decodePayload(type: header.type, payload: payload)
            #expect(decoded == message)
        }
    }

    @Test func streamDecoderHandlesFragmentationAndCoalescing() throws {
        let first = BridgeCodec.encode(.hello(protocolVersion: 1, engineVersion: "uxplay"), sequence: 1)
        let second = BridgeCodec.encode(
            .videoFrame(presentationTime: 99, isKeyframe: false, payload: Data(repeating: 7, count: 64)),
            sequence: 2
        )
        let combined = first + second

        var decoder = BridgeStreamDecoder()
        #expect(try decoder.append(combined.prefix(7)).isEmpty)
        #expect(decoder.bufferedByteCount == 7)

        let firstBatch = try decoder.append(combined.dropFirst(7).prefix(30))
        #expect(firstBatch.count == 1)
        #expect(firstBatch.first == .hello(protocolVersion: 1, engineVersion: "uxplay"))

        let secondBatch = try decoder.append(Data(combined.dropFirst(37)))
        #expect(secondBatch == [
            .videoFrame(presentationTime: 99, isKeyframe: false, payload: Data(repeating: 7, count: 64)),
        ])
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func rejectsMalformedFrames() {
        var badMagic = BridgeCodec.encode(.heartbeat)
        badMagic[0] = 0
        #expect(throws: BridgeProtocolError.invalidMagic) {
            _ = try BridgeCodec.decodeHeader(badMagic)
        }

        #expect(throws: BridgeProtocolError.truncated) {
            _ = try BridgeCodec.decodeHeader(Data(repeating: 0, count: 10))
        }

        var badVersion = BridgeCodec.encode(.heartbeat)
        badVersion[4] = 0
        badVersion[5] = 9
        #expect(throws: BridgeProtocolError.unsupportedVersion(9)) {
            _ = try BridgeCodec.decodeHeader(badVersion)
        }

        #expect(throws: BridgeProtocolError.invalidEnum(42)) {
            _ = try BridgeCodec.decodePayload(type: 42, payload: Data())
        }
    }
}
