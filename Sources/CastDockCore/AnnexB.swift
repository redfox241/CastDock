import Foundation

/// Utilities for parsing and converting H.264/H.265 Annex-B byte streams as
/// forwarded by the UxPlay bridge helper.
public enum AnnexB {
    /// Returns the byte range of each NAL unit, excluding its start code.
    /// Handles both 3-byte (`00 00 01`) and 4-byte (`00 00 00 01`) start codes.
    public static func nalRanges(in data: Data) -> [Range<Int>] {
        guard !data.isEmpty else { return [] }
        return data.withUnsafeBytes { raw -> [Range<Int>] in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var ranges: [Range<Int>] = []
            var searchIndex = 0
            var currentNALStart: Int?

            func nextStartCode(from index: Int) -> (start: Int, length: Int)? {
                var i = index
                while i + 2 < count {
                    if bytes[i] == 0, bytes[i + 1] == 0 {
                        if bytes[i + 2] == 1 {
                            return (i, 3)
                        }
                        if i + 3 < count, bytes[i + 2] == 0, bytes[i + 3] == 1 {
                            return (i, 4)
                        }
                    }
                    i += 1
                }
                return nil
            }

            while let start = nextStartCode(from: searchIndex) {
                if let nalStart = currentNALStart, nalStart < start.start {
                    ranges.append(nalStart ..< start.start)
                }
                let next = start.start + start.length
                if next < count {
                    currentNALStart = next
                } else {
                    currentNALStart = nil
                }
                searchIndex = next
            }
            if let nalStart = currentNALStart, nalStart < count {
                ranges.append(nalStart ..< count)
            }
            return ranges
        }
    }

    /// Returns copies of each NAL unit without start codes.
    public static func nalUnits(in data: Data) -> [Data] {
        nalRanges(in: data).map { data.subdata(in: $0) }
    }

    public static func nalType(headerByte: UInt8, codec: VideoCodec) -> UInt8 {
        switch codec {
        case .h264:
            headerByte & 0x1F
        case .hevc:
            (headerByte >> 1) & 0x3F
        }
    }

    /// Converts an Annex-B access unit into the 4-byte length-prefixed format
    /// expected by VideoToolbox (AVCC/HVCC).
    public static func avccAccessUnit(from annexB: Data) -> Data {
        var output = Data()
        for range in nalRanges(in: annexB) {
            let length = UInt32(range.count)
            output.append(UInt8((length >> 24) & 0xFF))
            output.append(UInt8((length >> 16) & 0xFF))
            output.append(UInt8((length >> 8) & 0xFF))
            output.append(UInt8(length & 0xFF))
            output.append(annexB.subdata(in: range))
        }
        return output
    }

    /// Converts 4-byte length-prefixed AVCC/HVCC data into Annex-B. Used by
    /// tests and diagnostic tooling.
    public static func annexB(fromAVCC data: Data) -> Data {
        var output = Data()
        var offset = 0
        let bytes = [UInt8](data)
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) << 24
                | Int(bytes[offset + 1]) << 16
                | Int(bytes[offset + 2]) << 8
                | Int(bytes[offset + 3])
            offset += 4
            guard length > 0, offset + length <= bytes.count else { break }
            output.append(contentsOf: [0, 0, 0, 1])
            output.append(contentsOf: bytes[offset ..< offset + length])
            offset += length
        }
        return output
    }

    public static func parameterSets(
        in data: Data,
        codec: VideoCodec
    ) -> (vps: Data?, sps: Data?, pps: Data?) {
        var vps: Data?
        var sps: Data?
        var pps: Data?
        for unit in nalUnits(in: data) {
            guard let first = unit.first else { continue }
            let type = nalType(headerByte: first, codec: codec)
            switch codec {
            case .h264:
                if type == 7, sps == nil { sps = unit }
                if type == 8, pps == nil { pps = unit }
            case .hevc:
                if type == 32, vps == nil { vps = unit }
                if type == 33, sps == nil { sps = unit }
                if type == 34, pps == nil { pps = unit }
            }
        }
        return (vps, sps, pps)
    }

    public static func isKeyframe(_ data: Data, codec: VideoCodec) -> Bool {
        for unit in nalUnits(in: data) {
            guard let first = unit.first else { continue }
            let type = nalType(headerByte: first, codec: codec)
            switch codec {
            case .h264:
                if type == 5 { return true }
            case .hevc:
                if (16 ... 21).contains(type) { return true }
            }
        }
        return false
    }
}
