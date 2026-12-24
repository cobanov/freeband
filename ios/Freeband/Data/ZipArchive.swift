import Compression
import Foundation

/// Reads zip files, with a password or without: enough for the Mi Fitness data copy
/// (docs/MIFITNESS-EXPORT.md section 1). Written from PKWARE's APPNOTE.TXT; the numbers in the
/// comments are its sections. Traditional encryption (6.1) with stored or deflated entries; no
/// AES, no zip64, no split files.
struct ZipArchive {
    enum Failure: Error, Equatable {
        case notAZip
        case damaged
        /// AES encryption, zip64 or another compression.
        case unsupported
        case needsPassword
        case wrongPassword
    }

    struct Entry: Equatable, Sendable {
        var name: String
        var flags: UInt16
        var method: UInt16
        var time: UInt16
        var crc: UInt32
        var packedSize: Int
        var size: Int
        /// Of the local header.
        var offset: Int

        var isEncrypted: Bool { flags & 1 != 0 }
    }

    let entries: [Entry]
    private let data: Data

    /// `data` may be memory-mapped: only the parts that are read are touched.
    init(_ data: Data) throws {
        // Slices keep their parent's indices; offsets here count from 0.
        self.data = data.startIndex == 0 ? data : Data(data)
        entries = try Self.directory(self.data)
    }

    static func looksLikeZip(_ start: some Collection<UInt8>) -> Bool { start.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    // MARK: the directory

    private static func u16(_ d: Data, _ i: Int) -> UInt16 { UInt16(d[i]) | UInt16(d[i + 1]) << 8 }
    private static func u32(_ d: Data, _ i: Int) -> UInt32 { UInt32(u16(d, i)) | UInt32(u16(d, i + 2)) << 16 }

    private static func directory(_ d: Data) throws -> [Entry] {
        // 4.3.16: the end record is 22 bytes and a comment of up to 65,535, at the very end.
        guard d.count >= 22 else { throw Failure.notAZip }
        var end = d.count - 22
        let lowest = max(0, end - 0xFFFF)
        while end >= lowest, u32(d, end) != 0x0605_4B50 { end -= 1 }
        guard end >= lowest else { throw Failure.notAZip }
        let count = Int(u16(d, end + 10)), start = Int(u32(d, end + 16))
        guard count != 0xFFFF, start != 0xFFFF_FFFF else { throw Failure.unsupported }

        var entries: [Entry] = []
        var at = start
        for _ in 0 ..< count {  // 4.3.12
            guard at + 46 <= end, u32(d, at) == 0x0201_4B50 else { throw Failure.damaged }
            let nameLength = Int(u16(d, at + 28)), extra = Int(u16(d, at + 30)), comment = Int(u16(d, at + 32))
            guard at + 46 + nameLength + extra + comment <= end else { throw Failure.damaged }
            entries.append(Entry(name: String(decoding: d[(at + 46) ..< (at + 46 + nameLength)], as: UTF8.self),
                                 flags: u16(d, at + 8), method: u16(d, at + 10), time: u16(d, at + 12), crc: u32(d, at + 16),
                                 packedSize: Int(u32(d, at + 20)), size: Int(u32(d, at + 24)), offset: Int(u32(d, at + 42))))
            at += 46 + nameLength + extra + comment
        }
        return entries
    }

    // MARK: reading an entry

    /// Bytes read, and handed out, at a time.
    static let chunk = 1 << 16

    /// Hands the entry's contents to `take`, a piece at a time. Nothing handed out is certain until
    /// this returns: a wrong password may show only at the end, in the CRC.
    func read(_ entry: Entry, password: String?, _ take: @escaping ([UInt8]) throws -> Void) throws {
        guard entry.method == 0 || entry.method == 8, entry.flags & 0x40 == 0,
              entry.packedSize != 0xFFFF_FFFF, entry.size != 0xFFFF_FFFF, entry.offset != 0xFFFF_FFFF else { throw Failure.unsupported }
        // 4.3.7. Its own sizes can be 0 (flag bit 3): the directory has them.
        let at = entry.offset
        guard at + 30 <= data.count, Self.u32(data, at) == 0x0403_4B50 else { throw Failure.damaged }
        var from = at + 30 + Int(Self.u16(data, at + 26)) + Int(Self.u16(data, at + 28))
        let to = from + entry.packedSize
        guard to <= data.count else { throw Failure.damaged }

        var cipher: ZipCipher?
        if entry.isEncrypted {
            guard let password, !password.isEmpty else { throw Failure.needsPassword }
            guard entry.packedSize >= 12 else { throw Failure.damaged }
            var c = ZipCipher(password: password)
            var header = [UInt8](data[from ..< from + 12])
            c.decrypt(&header)
            let check = entry.flags & 8 != 0 ? UInt8(entry.time >> 8) : UInt8(entry.crc >> 24)
            guard header[11] == check else { throw Failure.wrongPassword }
            cipher = c
            from += 12
        }
        // What a wrong password that passed the one-byte check looks like further on.
        let broken = entry.isEncrypted ? Failure.wrongPassword : Failure.damaged

        var crc = CRC32()
        var written = 0
        var failure: Error?
        func out(_ bytes: [UInt8]) throws {
            written += bytes.count
            guard written <= entry.size else { throw broken }
            crc.update(bytes)
            try take(bytes)
        }

        // The filter calls back for each piece it has unpacked; an error thrown in there is kept
        // and thrown from here, whatever the filter makes of it.
        var inflate: OutputFilter?
        if entry.method == 8 {
            inflate = try OutputFilter(.decompress, using: .zlib, bufferCapacity: Self.chunk) { piece in
                guard failure == nil, let piece, !piece.isEmpty else { return }
                do { try out([UInt8](piece)) } catch { failure = error }
            }
        }
        while from < to {
            let next = min(from + Self.chunk, to)
            var bytes = [UInt8](data[from ..< next])
            cipher?.decrypt(&bytes)
            if let inflate {
                do { try inflate.write(Data(bytes)) } catch { throw failure ?? broken }
                if let failure { throw failure }
            } else {
                try out(bytes)
            }
            from = next
        }
        if let inflate {
            do { try inflate.finalize() } catch { throw failure ?? broken }
            if let failure { throw failure }
        }
        guard written == entry.size, crc.value == entry.crc else { throw broken }
    }
}

/// CRC-32 as zip uses it, a piece at a time.
struct CRC32 {
    static let table: [UInt32] = (0 ..< 256).map { n in
        (0 ..< 8).reduce(UInt32(n)) { c, _ in c & 1 != 0 ? c >> 1 ^ 0xEDB8_8320 : c >> 1 }
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var value: UInt32 { ~state }

    mutating func update(_ bytes: [UInt8]) {
        let table = Self.table
        var c = state
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ c >> 8 }
        state = c
    }
}

/// The traditional zip encryption, APPNOTE 6.1.
struct ZipCipher {
    private var key0: UInt32 = 0x1234_5678
    private var key1: UInt32 = 0x2345_6789
    private var key2: UInt32 = 0x3456_7890
    private let table = CRC32.table

    init(password: String) {
        for b in password.utf8 { update(b) }
    }

    private mutating func update(_ plain: UInt8) {
        key0 = table[Int((key0 ^ UInt32(plain)) & 0xFF)] ^ key0 >> 8
        key1 = (key1 &+ key0 & 0xFF) &* 134_775_813 &+ 1
        key2 = table[Int((key2 ^ key1 >> 24) & 0xFF)] ^ key2 >> 8
    }

    mutating func decrypt(_ bytes: inout [UInt8]) {
        for i in bytes.indices {
            let t = key2 & 0xFFFF | 2
            let plain = bytes[i] ^ UInt8(truncatingIfNeeded: (t &* (t ^ 1)) >> 8)
            update(plain)
            bytes[i] = plain
        }
    }
}
