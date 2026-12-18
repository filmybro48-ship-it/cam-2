import Foundation

public enum QBTPacketType: UInt8 { case control = 1, video = 2, audio = 3, depth = 4, keepalive = 5, ack = 6, error = 7 }
public enum QBTProtocolError: Error { case truncatedHeader, badMagic, unsupportedVersion, invalidType, oversizedPayload, truncatedPayload }
public struct QBTPacket {
    public static let headerSize = 24
    public static let maxPayload = 16 * 1024 * 1024
    public static let major: UInt8 = 1
    public let type: QBTPacketType
    public let flags: UInt16
    public let ptsMicroseconds: UInt64
    public let sequence: UInt32
    public let payload: Data

    public func encoded() throws -> Data {
        guard payload.count <= Self.maxPayload else { throw QBTProtocolError.oversizedPayload }
        var data = Data([0x51, 0x42, 0x54, 0x4e, Self.major, type.rawValue])
        data.appendLE(flags); data.appendLE(UInt32(payload.count)); data.appendLE(ptsMicroseconds); data.appendLE(sequence)
        data.append(payload)
        return data
    }
    public static func decode(_ data: Data) throws -> (packet: QBTPacket, consumed: Int) {
        guard data.count >= headerSize else { throw QBTProtocolError.truncatedHeader }
        guard data.prefix(4) == Data([0x51,0x42,0x54,0x4e]) else { throw QBTProtocolError.badMagic }
        guard data[4] == major else { throw QBTProtocolError.unsupportedVersion }
        guard let type = QBTPacketType(rawValue: data[5]) else { throw QBTProtocolError.invalidType }
        let flags: UInt16 = data.readLE(at: 6)
        let length: UInt32 = data.readLE(at: 8)
        guard length <= maxPayload else { throw QBTProtocolError.oversizedPayload }
        let total = headerSize + Int(length)
        guard data.count >= total else { throw QBTProtocolError.truncatedPayload }
        let packet = QBTPacket(type: type, flags: flags, ptsMicroseconds: data.readLE(at: 12), sequence: data.readLE(at: 20), payload: data.subdata(in: headerSize..<total))
        return (packet, total)
    }
}
private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) { var v = value.littleEndian; Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) } }
    func readLE<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        withUnsafeBytes { raw in withUnsafeMutableBytes(of: &value) { dst in dst.copyBytes(from: raw[offset..<(offset + MemoryLayout<T>.size)]) } }
        return T(littleEndian: value)
    }
}
