import Compression
import Foundation

/// Reads where lightning struck from one of the GOES satellites' lightning files (netCDF-4, which is HDF5 inside).
/// Only what those files use of HDF5 is understood, and every read is checked: the file comes from the web.
struct LightningFile {
    struct Broken: Error {}

    /// The flashes in the order they were seen, or nil if the file makes no sense.
    static func flashes(in data: Data) -> [Maidenhead.Point]? {
        let file = LightningFile(bytes: [UInt8](data))
        guard file.bytes.starts(with: [0x89, 0x48, 0x44, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]),
              let lat = try? file.floats("flash_lat"), let lon = try? file.floats("flash_lon"), lat.count == lon.count else { return nil }
        return zip(lat, lon).compactMap { la, lo in
            // -999 where there is no reading.
            abs(la) <= 90 && abs(lo) <= 180 ? Maidenhead.Point(latitude: Double(la), longitude: Double(lo)) : nil
        }
    }

    /// More than any 20 seconds hold.
    private static let most = 200_000
    private let bytes: [UInt8]

    private func number(_ at: Int, _ size: Int) throws -> Int {
        guard at >= 0, size <= 8, at <= bytes.count - size else { throw Broken() }
        var v: UInt64 = 0
        for i in (0..<size).reversed() { v = v << 8 | UInt64(bytes[at + i]) }
        guard let n = Int(exactly: v) else { throw Broken() }
        return n
    }

    private func has(_ text: String, at: Int) -> Bool {
        at >= 0 && at <= bytes.count - text.utf8.count && bytes[at..<(at + text.utf8.count)].elementsEqual(text.utf8)
    }

    /// Where a variable's header is. A link is stored as its name's length, the name and then the address, so
    /// the name that is followed by the address of a header is the one, whatever index it is filed under.
    private func header(of name: String) throws -> Int {
        let key = [UInt8(name.utf8.count)] + name.utf8
        var at = 0
        while at <= bytes.count - key.count - 8 {
            guard let i = bytes[at..<(bytes.count - key.count - 7)].firstIndex(of: key[0]) else { break }
            if bytes[i..<(i + key.count)].elementsEqual(key), let to = try? number(i + key.count, 8), has("OHDR", at: to) { return to }
            at = i + 1
        }
        throw Broken()
    }

    private func floats(_ name: String) throws -> [Float] {
        var count: Int?, isFloat = false, chunk = 0, tree: Int?, whole: Int?, filters: [Int] = []
        for m in try messages(at: header(of: name)) {
            let at = m.at
            switch m.type {
            case 0x01: // One dimension.
                let version = try number(at, 1)
                guard try number(at + 1, 1) == 1 else { throw Broken() }
                count = try number(at + (version == 1 ? 8 : 4), 8)
            case 0x03: // A little-endian 4-byte float.
                isFloat = try number(at, 1) & 0x0F == 1 && number(at + 1, 1) & 1 == 0 && number(at + 4, 4) == 4
            case 0x08:
                guard try number(at, 1) == 3 else { throw Broken() }
                switch try number(at + 1, 1) {
                case 1: whole = try number(at + 2, 8)
                case 2:
                    guard try number(at + 2, 1) == 2 else { throw Broken() }
                    // All ones where nothing was written.
                    tree = try? number(at + 3, 8)
                    chunk = try number(at + 11, 4)
                default: throw Broken()
                }
            case 0x0B: filters = try self.filters(at: at)
            default: break
            }
        }
        guard isFloat, let count, count <= Self.most else { throw Broken() }
        if count == 0 { return [] }
        if let whole { return try Self.floats(slice(whole, count * 4), count) }
        guard let tree, (1...Self.most).contains(chunk) else { throw Broken() }
        var out = [Float](repeating: -999, count: count), left = 4096
        try chunks(at: tree, &left) { at, size, mask, start in
            var raw = try slice(at, size)
            for (i, f) in filters.enumerated().reversed() where mask >> i & 1 == 0 {
                switch f {
                case 1: raw = try Self.inflated(raw, chunk * 4)
                case 2: raw = Self.unshuffled(raw, 4)
                case 3: raw = raw.dropLast(4)
                default: throw Broken()
                }
            }
            for (i, v) in try Self.floats(raw, chunk).enumerated() where start < count && i < count - start { out[start + i] = v }
        }
        return out
    }

    private func slice(_ at: Int, _ size: Int) throws -> [UInt8] {
        guard at >= 0, size >= 0, size <= bytes.count, at <= bytes.count - size else { throw Broken() }
        return Array(bytes[at..<(at + size)])
    }

    private func messages(at header: Int) throws -> [(type: Int, at: Int)] {
        let flags = try number(header + 5, 1), sizeBytes = 1 << (flags & 3)
        var at = header + 6
        if flags & 0x20 != 0 { at += 16 }
        if flags & 0x10 != 0 { at += 4 }
        var blocks = [(at + sizeBytes, try number(at, sizeBytes))], out: [(Int, Int)] = [], i = 0
        while i < blocks.count {
            guard blocks.count < 64, blocks[i].1 <= bytes.count else { throw Broken() }
            var p = blocks[i].0
            let end = p + blocks[i].1, head = flags & 4 != 0 ? 6 : 4
            i += 1
            while p + head <= end {
                let type = try number(p, 1), size = try number(p + 1, 2)
                p += head
                if type == 0x10 {
                    let to = try number(p, 8), length = try number(p + 8, 8)
                    guard has("OCHK", at: to), length >= 8 else { throw Broken() }
                    blocks.append((to + 4, length - 8))
                } else { out.append((type, p)) }
                p += size
            }
        }
        return out
    }

    private func filters(at start: Int) throws -> [Int] {
        let version = try number(start, 1), count = try number(start + 1, 1)
        var at = start + (version == 1 ? 8 : 2), out: [Int] = []
        for _ in 0..<count {
            let id = try number(at, 2)
            at += 2
            var name = 0
            if version == 1 || id >= 256 { name = try number(at, 2); at += 2 }
            let values = try number(at + 2, 2)
            at += 4 + name + 4 * values
            if version == 1, values % 2 == 1 { at += 4 }
            out.append(id)
        }
        return out
    }

    /// Visits each stored piece of an array: where it is, its size, the filters it skipped, and its first index.
    private func chunks(at node: Int, _ left: inout Int, _ visit: (Int, Int, Int, Int) throws -> Void) throws {
        left -= 1
        guard left > 0, has("TREE", at: node), try number(node + 4, 1) == 1 else { throw Broken() }
        let level = try number(node + 5, 1), used = try number(node + 6, 2)
        for i in 0..<used {
            // Each key is a size, a mask and two offsets, then the address.
            let key = node + 24 + i * 32, to = try number(key + 24, 8)
            left -= 1
            guard left > 0 else { throw Broken() }
            if level == 0 { try visit(to, number(key, 4), number(key + 4, 4), number(key + 8, 8)) } else { try chunks(at: to, &left, visit) }
        }
    }

    private static func inflated(_ raw: [UInt8], _ size: Int) throws -> [UInt8] {
        // Two bytes of zlib's own come before the deflated data.
        guard raw.count > 2 else { throw Broken() }
        var out = [UInt8](repeating: 0, count: size)
        let n = raw.withUnsafeBufferPointer { compression_decode_buffer(&out, size, $0.baseAddress! + 2, raw.count - 2, nil, COMPRESSION_ZLIB) }
        guard n == size else { throw Broken() }
        return out
    }

    /// Undoes HDF5's sorting of each value's first bytes together, then the second ones, and so on.
    private static func unshuffled(_ raw: [UInt8], _ width: Int) -> [UInt8] {
        let n = raw.count / width
        var out = raw
        for i in 0..<n { for b in 0..<width { out[i * width + b] = raw[b * n + i] } }
        return out
    }

    private static func floats(_ raw: [UInt8], _ count: Int) throws -> [Float] {
        guard raw.count >= count * 4 else { throw Broken() }
        var out = [Float](repeating: 0, count: count)
        // Read whole: putting the four bytes together in one expression is more than Xcode 26 can type-check.
        raw.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let bits: UInt32 = bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                out[i] = Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
        return out
    }
}
