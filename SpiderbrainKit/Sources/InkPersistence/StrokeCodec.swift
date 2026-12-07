import Foundation
import InkCore

/// Packs a stroke into bytes for the saved document.
///
/// A stroke never changes once drawn, so it's stored as one opaque blob: one
/// document operation per stroke instead of hundreds, and no merge bookkeeping
/// per point. Layout, little-endian:
///
///     UInt8   format version (1)
///     UInt64  order: where the stroke sits in drawing order
///     16 B    stroke id
///     UInt32  style length, then the style as JSON
///     UInt32  point count, then 36 bytes per point:
///             x, y, timestamp as Float64; force, altitude, azimuth as Float32
///
/// Positions stay Float64: world coordinates far from the origin need it.
/// Pressure and tilt survive at Float32 precision, far finer than the hardware.
public enum StrokeCodec {

    public struct Corrupt: Error, Equatable {
        public let reason: String
    }

    static let formatVersion: UInt8 = 1

    public static func encode(_ stroke: Stroke, order: UInt64) -> Data {
        var data = Data()
        data.reserveCapacity(32 + stroke.points.count * 36)
        append(formatVersion, to: &data)
        append(order, to: &data)
        withUnsafeBytes(of: stroke.id.uuid) { data.append(contentsOf: $0) }
        let style = (try? JSONEncoder().encode(stroke.style)) ?? Data()
        append(UInt32(style.count), to: &data)
        data.append(style)
        append(UInt32(stroke.points.count), to: &data)
        for p in stroke.points {
            append(p.position.x, to: &data)
            append(p.position.y, to: &data)
            append(p.timestamp, to: &data)
            append(Float(p.force), to: &data)
            append(Float(p.altitude), to: &data)
            append(Float(p.azimuth), to: &data)
        }
        return data
    }

    public static func decode(_ data: Data) throws -> (stroke: Stroke, order: UInt64) {
        var cursor = data.startIndex

        func read<T>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard cursor + size <= data.endIndex else { throw Corrupt(reason: "truncated") }
            defer { cursor += size }
            return data[cursor..<cursor + size].withUnsafeBytes { $0.loadUnaligned(as: T.self) }
        }

        let version = try read(UInt8.self)
        guard version == formatVersion else { throw Corrupt(reason: "unknown version \(version)") }
        let order = try read(UInt64.self)
        let uuid = try read(uuid_t.self)

        let styleLength = Int(try read(UInt32.self))
        guard cursor + styleLength <= data.endIndex else { throw Corrupt(reason: "truncated style") }
        let style = try JSONDecoder().decode(InkStyle.self, from: data[cursor..<cursor + styleLength])
        cursor += styleLength

        let count = Int(try read(UInt32.self))
        guard data.endIndex - cursor >= count * 36 else { throw Corrupt(reason: "truncated points") }
        var points: [InkPoint] = []
        points.reserveCapacity(count)
        for _ in 0..<count {
            let x = try read(Double.self), y = try read(Double.self), t = try read(Double.self)
            let force = try read(Float.self), altitude = try read(Float.self), azimuth = try read(Float.self)
            points.append(InkPoint(
                position: Vec2(x, y),
                force: Double(force),
                altitude: Double(altitude),
                azimuth: Double(azimuth),
                timestamp: t
            ))
        }
        return (Stroke(id: UUID(uuid: uuid), points: points, style: style), order)
    }

    private static func append<T>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }
}
