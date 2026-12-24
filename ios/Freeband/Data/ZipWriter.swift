import Compression
import Foundation

/// Writes a zip with one deflated entry, a piece at a time, so its contents never have to be in
/// memory at once. From PKWARE's APPNOTE.TXT, like ZipArchive; the numbers are its sections.
final class ZipWriter {
    enum Failure: Error { case tooLarge }

    private let handle: FileHandle
    private let name: [UInt8]
    private let time: UInt16
    private let day: UInt16
    private var deflate: OutputFilter?
    private var crc = CRC32()
    private var size = 0
    private var packed = 0

    init(_ url: URL, entry: String, date: Date = Date(), calendar: Calendar = .current) throws {
        // Unreadable while the phone is locked, but a file already open can still be finished.
        try Data().write(to: url, options: .completeFileProtectionUnlessOpen)
        handle = try FileHandle(forWritingTo: url)
        name = Array(entry.utf8)
        // 4.4.6: MS-DOS time, two-second steps from 1980.
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let hour = UInt16(c.hour ?? 0), minute = UInt16(c.minute ?? 0), second = UInt16((c.second ?? 0) / 2)
        time = hour << 11 | minute << 5 | second
        let year = UInt16(min(max((c.year ?? 1980) - 1980, 0), 127)), month = UInt16(c.month ?? 1)
        day = year << 9 | month << 5 | UInt16(c.day ?? 1)

        // 4.3.7. `finish` writes the sizes and the CRC over these.
        var header = Bytes()
        header.add(0x0403_4B50 as UInt32)
        header.add(contentsOf: fields())
        header.add(0 as UInt16)  // no extra field
        header.add(contentsOf: name)
        try handle.write(contentsOf: header.data)
        deflate = try OutputFilter(.compress, using: .zlib, bufferCapacity: ZipArchive.chunk) { [unowned self] piece in
            guard let piece, !piece.isEmpty else { return }
            self.packed += piece.count
            try self.handle.write(contentsOf: piece)
        }
    }

    func write(_ bytes: Data) throws {
        crc.update([UInt8](bytes))
        size += bytes.count
        try deflate?.write(bytes)
    }

    func finish() throws {
        try deflate?.finalize()
        deflate = nil
        let start = 30 + name.count + packed
        // No zip64: sizes and offsets are 32 bits.
        guard size < 0xFFFF_FFFF, start < 0xFFFF_FFFF else { throw Failure.tooLarge }

        // 4.3.12
        var directory = Bytes()
        directory.add(0x0201_4B50 as UInt32)
        directory.add(20 as UInt16)  // made by version 2.0
        directory.add(contentsOf: fields())
        for _ in 0 ..< 4 { directory.add(0 as UInt16) }  // extra field, comment, disk, internal attributes
        directory.add(0 as UInt32)  // external attributes
        directory.add(0 as UInt32)  // where the local header is
        directory.add(contentsOf: name)
        // 4.3.16
        var end = Bytes()
        end.add(0x0605_4B50 as UInt32)
        end.add(0 as UInt16)
        end.add(0 as UInt16)
        end.add(1 as UInt16)
        end.add(1 as UInt16)
        end.add(UInt32(directory.data.count))
        end.add(UInt32(start))
        end.add(0 as UInt16)
        try handle.write(contentsOf: directory.data + end.data)

        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data(fields()))
        try handle.close()
    }

    /// What the local header and the directory share: from the version needed to the name's length.
    private func fields() -> [UInt8] {
        var out = Bytes()
        out.add(20 as UInt16)  // needs version 2.0
        out.add(0x0800 as UInt16)  // 4.4.4, bit 11: the name is UTF-8
        out.add(8 as UInt16)  // deflated
        out.add(time)
        out.add(day)
        out.add(crc.value)
        out.add(UInt32(truncatingIfNeeded: packed))
        out.add(UInt32(truncatingIfNeeded: size))
        out.add(UInt16(name.count))
        return [UInt8](out.data)
    }

    /// Little-endian numbers, one after another.
    private struct Bytes {
        var data = Data()

        mutating func add<T: FixedWidthInteger>(_ v: T) {
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }

        mutating func add(contentsOf bytes: [UInt8]) { data.append(contentsOf: bytes) }
    }
}
