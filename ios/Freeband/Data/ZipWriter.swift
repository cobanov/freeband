import Compression
import Foundation

/// Writes a zip of deflated entries, one after another and a piece at a time, so their contents
/// never have to be in memory at once. From PKWARE's APPNOTE.TXT, like ZipArchive; the numbers are
/// its sections.
final class ZipWriter {
    enum Failure: Error { case tooLarge }

    private struct Entry {
        let name: [UInt8]
        /// Where its local header is.
        let start: Int
        var crc = CRC32()
        var size = 0
        var packed = 0
    }

    private let handle: FileHandle
    private let time: UInt16
    private let day: UInt16
    private var deflate: OutputFilter?
    private var written: [Entry] = []
    /// The one being written.
    private var entry: Entry

    init(_ url: URL, entry: String, date: Date = Date(), calendar: Calendar = .current) throws {
        // Unreadable while the phone is locked, but a file already open can still be finished.
        try Data().write(to: url, options: .completeFileProtectionUnlessOpen)
        handle = try FileHandle(forWritingTo: url)
        // 4.4.6: MS-DOS time, two-second steps from 1980.
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let hour = UInt16(c.hour ?? 0), minute = UInt16(c.minute ?? 0), second = UInt16((c.second ?? 0) / 2)
        time = hour << 11 | minute << 5 | second
        let year = UInt16(min(max((c.year ?? 1980) - 1980, 0), 127)), month = UInt16(c.month ?? 1)
        day = year << 9 | month << 5 | UInt16(c.day ?? 1)
        self.entry = Entry(name: Array(entry.utf8), start: 0)
        try begin()
    }

    /// Closes the entry being written and starts another.
    func next(_ name: String) throws {
        try close()
        entry = Entry(name: Array(name.utf8), start: Int(try handle.offset()))
        try begin()
    }

    private func begin() throws {
        // 4.3.7. `close` writes the sizes and the CRC over these.
        var header = Bytes()
        header.add(0x0403_4B50 as UInt32)
        header.add(contentsOf: fields(entry))
        header.add(0 as UInt16)  // no extra field
        header.add(contentsOf: entry.name)
        try handle.write(contentsOf: header.data)
        deflate = try OutputFilter(.compress, using: .zlib, bufferCapacity: ZipArchive.chunk) { [unowned self] piece in
            guard let piece, !piece.isEmpty else { return }
            self.entry.packed += piece.count
            try self.handle.write(contentsOf: piece)
        }
    }

    func write(_ bytes: Data) throws {
        entry.crc.update([UInt8](bytes))
        entry.size += bytes.count
        try deflate?.write(bytes)
    }

    private func close() throws {
        try deflate?.finalize()
        deflate = nil
        // No zip64: sizes and offsets are 32 bits.
        let end = try handle.offset()
        guard entry.size < 0xFFFF_FFFF, end < 0xFFFF_FFFF else { throw Failure.tooLarge }
        try handle.seek(toOffset: UInt64(entry.start) + 4)
        try handle.write(contentsOf: Data(fields(entry)))
        try handle.seek(toOffset: end)
        written.append(entry)
    }

    func finish() throws {
        try close()
        let start = Int(try handle.offset())

        // 4.3.12
        var directory = Bytes()
        for entry in written {
            directory.add(0x0201_4B50 as UInt32)
            directory.add(20 as UInt16)  // made by version 2.0
            directory.add(contentsOf: fields(entry))
            for _ in 0 ..< 4 { directory.add(0 as UInt16) }  // extra field, comment, disk, internal attributes
            directory.add(0 as UInt32)  // external attributes
            directory.add(UInt32(entry.start))  // where the local header is
            directory.add(contentsOf: entry.name)
        }
        // 4.3.16
        var end = Bytes()
        end.add(0x0605_4B50 as UInt32)
        end.add(0 as UInt16)
        end.add(0 as UInt16)
        end.add(UInt16(written.count))
        end.add(UInt16(written.count))
        end.add(UInt32(directory.data.count))
        end.add(UInt32(start))
        end.add(0 as UInt16)
        try handle.write(contentsOf: directory.data + end.data)
        try handle.close()
    }

    /// What the local header and the directory share: from the version needed to the name's length.
    private func fields(_ entry: Entry) -> [UInt8] {
        var out = Bytes()
        out.add(20 as UInt16)  // needs version 2.0
        out.add(0x0800 as UInt16)  // 4.4.4, bit 11: the name is UTF-8
        out.add(8 as UInt16)  // deflated
        out.add(time)
        out.add(day)
        out.add(entry.crc.value)
        out.add(UInt32(truncatingIfNeeded: entry.packed))
        out.add(UInt32(truncatingIfNeeded: entry.size))
        out.add(UInt16(entry.name.count))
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
