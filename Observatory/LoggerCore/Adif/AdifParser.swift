import Foundation

/// Reads the records of an ADI file one at a time.
///
/// Files in the wild are loose about the format, so this accepts text around the fields, a missing
/// header, a last record with no `<EOR>`, names and markers in any case, UTF-8, UTF-16 or Latin-1
/// text, and lengths that count bytes, characters, or neither correctly. A record in which no field
/// could be read still comes out, empty, so that an import can account for it.
///
/// A crafted file can state lengths that are wrong in ways that would make each field look over
/// most of the file, so what those checks need is found once, up front (`Index`), and names and
/// numbers in tags are capped: parsing stays linear in the file's size.
struct AdifParser: Sequence, IteratorProtocol {
    private let bytes: [UInt8]
    private let index: Index
    private var position = 0
    private var headerEnded = false

    init(_ data: Data) {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) {
            bytes = Array(text.utf8)
        } else {
            bytes = Array(data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data)
        }
        index = Index(bytes)
    }

    init(_ text: String) {
        bytes = Array(text.utf8)
        index = Index(bytes)
    }

    /// Where the record and header ends, the long runs of space, and the running count of UTF-16
    /// units every `stride` bytes.
    private struct Index {
        static let stride = 16
        var recordEnds: [Int] = [], headerEnds: [Int] = []
        var spaceRuns: [Range<Int>] = []
        var units: [Int] = []

        init(_ b: [UInt8]) {
            var total = 0, runStart: Int?
            units.reserveCapacity(b.count / Self.stride + 1)
            for i in b.indices {
                if i % Self.stride == 0 { units.append(total) }
                total += Scanner.units(b[i])
                if Scanner.isSpace(b[i]) {
                    if runStart == nil { runStart = i }
                } else {
                    if let r = runStart, i - r >= Self.stride { spaceRuns.append(r..<i) }
                    runStart = nil
                }
                if b[i] == Scanner.open, i + 4 < b.count, b[i + 4] == Scanner.close,
                   b[i + 1] & 0xDF == UInt8(ascii: "E"), b[i + 2] & 0xDF == UInt8(ascii: "O") {
                    switch b[i + 3] & 0xDF {
                    case UInt8(ascii: "R"): recordEnds.append(i)
                    case UInt8(ascii: "H"): headerEnds.append(i)
                    default: break
                    }
                }
            }
            if let r = runStart, b.count - r >= Self.stride { spaceRuns.append(r..<b.count) }
            if b.count % Self.stride == 0 { units.append(total) }
        }

        /// The first element not below `value`, in a sorted array.
        static func lowerBound(_ a: [Int], _ value: Int) -> Int {
            var (lo, hi) = (0, a.count)
            while lo < hi {
                let mid = (lo + hi) / 2
                if a[mid] < value { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        static func holds(_ a: [Int], in range: Range<Int>) -> Bool {
            let k = lowerBound(a, range.lowerBound)
            return k < a.count && a[k] < range.upperBound
        }

        /// The end of the long run of space that holds `i`, if one does.
        func spaceRunEnd(holding i: Int) -> Int? {
            var (lo, hi) = (0, spaceRuns.count)
            while lo < hi {
                let mid = (lo + hi) / 2
                if spaceRuns[mid].upperBound <= i { lo = mid + 1 } else { hi = mid }
            }
            return lo < spaceRuns.count && spaceRuns[lo].contains(i) ? spaceRuns[lo].upperBound : nil
        }
    }

    /// How much of the file has been read, 0 to 1.
    var progress: Double { bytes.isEmpty ? 1 : Double(position) / Double(bytes.count) }

    mutating func next() -> AdifRecord? {
        var (i, ended) = (position, headerEnded)
        let record = bytes.withUnsafeBufferPointer { Self.nextRecord(Scanner(b: $0, index: index), &i, &ended) }
        (position, headerEnded) = (i, ended)
        return record
    }

    private static func nextRecord(_ s: Scanner, _ i: inout Int, _ headerEnded: inout Bool) -> AdifRecord? {
        var record = AdifRecord(), hasText = false
        while i < s.b.count {
            guard s.b[i] == Scanner.open else {
                if !Scanner.isSpace(s.b[i]) { hasText = true }
                i += 1
                continue
            }
            switch s.tag(at: i) {
            case .endOfRecord:
                i += Scanner.markerLength
                if hasText { return record }
            case .endOfHeader where !headerEnded:
                // Only the first one ends the header; all before it was header text.
                headerEnded = true
                i += Scanner.markerLength
                record = AdifRecord()
                hasText = false
            case .field(let name, let length, let start):
                hasText = true
                let (value, end) = s.value(from: start, length: length, record: record, name: name, headerEnded: headerEnded)
                // A blank field says nothing, so it must not hide an earlier one that did.
                if !value.isEmpty { record[name] = value }
                i = end
            case .endOfHeader, .none:
                hasText = true
                i += 1
            }
        }
        return hasText ? record : nil
    }

    private struct Scanner {
        let b: UnsafeBufferPointer<UInt8>
        let index: Index
        /// Longer than any field name or length in use, short enough that rereading one is cheap.
        static let maxName = 128, maxDigits = 12

        static let open = UInt8(ascii: "<"), close = UInt8(ascii: ">"), colon = UInt8(ascii: ":")
        /// "<EOR>" and "<EOH>".
        static let markerLength = 5

        enum Tag {
            case none, endOfRecord, endOfHeader
            case field(name: String, length: Int, valueStart: Int)
        }

        static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) }
        static func isDigit(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) }
        /// UTF-16 units the UTF-8 byte starts: none for a continuation byte, two for a 4-byte character.
        static func units(_ c: UInt8) -> Int { c & 0xC0 == 0x80 ? 0 : c >= 0xF0 ? 2 : 1 }

        /// The tag that starts at the "<" at `i`: a marker, `<NAME:LENGTH>` or `<NAME:LENGTH:TYPE>`.
        func tag(at i: Int) -> Tag {
            var j = i + 1
            guard j < b.count, b[j] == UInt8(ascii: "_") || (0x41...0x5A).contains(b[j] & 0xDF) else { return .none }
            while j < b.count, b[j] != Self.colon, b[j] != Self.close {
                if b[j] == Self.open || Self.isSpace(b[j]) || j - i > Self.maxName { return .none }
                j += 1
            }
            guard j < b.count else { return .none }
            let nameEnd = j
            if b[j] == Self.close {
                guard j - i == 4, b[i + 1] & 0xDF == UInt8(ascii: "E"), b[i + 2] & 0xDF == UInt8(ascii: "O") else { return .none }
                switch b[i + 3] & 0xDF {
                case UInt8(ascii: "R"): return .endOfRecord
                case UInt8(ascii: "H"): return .endOfHeader
                default: return .none
                }
            }
            j += 1
            var length = 0
            let digits = j
            while j < b.count, Self.isDigit(b[j]) {
                guard j - digits < Self.maxDigits else { return .none }
                length = Swift.min(length * 10 + Int(b[j] - 0x30), b.count)
                j += 1
            }
            guard j > digits, j < b.count else { return .none }
            if b[j] == Self.colon { j += 2 }
            guard j < b.count, b[j] == Self.close else { return .none }
            return .field(name: String(decoding: b[(i + 1)..<nameEnd], as: UTF8.self).uppercased(), length: length, valueStart: j + 1)
        }

        /// The value at `start`, and where reading goes on. The stated length is believed when a tag
        /// or the end of the file follows it, whether it counts bytes or characters. Otherwise it is
        /// wrong, and the value runs to the next tag, cut to the stated length.
        func value(from start: Int, length: Int, record: AdifRecord, name: String, headerEnded: Bool) -> (String, Int) {
            func fits(_ end: Int) -> Bool {
                guard let follows = tagAfterSpace(end) else { return false }
                return !swallowsMarker(start..<end, follows: follows, record: record, name: name, headerEnded: headerEnded)
            }
            let byteEnd = start + length
            if fits(byteEnd) { return (text(start..<byteEnd), byteEnd) }
            let characterEnd = end(ofCharacters: length, from: start)
            if characterEnd != byteEnd, fits(characterEnd) { return (text(start..<characterEnd), characterEnd) }

            var end = start
            while end < b.count {
                if b[end] == Self.open, isTag(at: end) { break }
                end += 1
            }
            let whole = text(start..<end)
            guard whole.utf16.count > length else { return (whole, end) }
            return (String(decoding: whole.utf16.prefix(length), as: UTF16.self).trimmed, end)
        }

        /// The tag that follows `end` after any space. Nil when other text follows; `Tag.none` at
        /// the end of the file.
        private func tagAfterSpace(_ end: Int) -> Tag? {
            guard end <= b.count else { return nil }
            var j = end
            while j < b.count, Self.isSpace(b[j]) {
                j = j - end == Index.stride ? index.spaceRunEnd(holding: j) ?? j + 1 : j + 1
            }
            guard j < b.count else { return Tag.none }
            return b[j] == Self.open && isTag(at: j) ? tag(at: j) : nil
        }

        private func isTag(at i: Int) -> Bool {
            if case .none = tag(at: i) { false } else { true }
        }

        /// Whether a value holding a record or header end is really a wrong length that ran over it.
        /// A comment may contain "<EOR>", but believing a wrong length would lose a whole contact, so
        /// the record has to go on visibly afterwards.
        private func swallowsMarker(_ range: Range<Int>, follows: Tag, record: AdifRecord, name: String, headerEnded: Bool) -> Bool {
            if !headerEnded, Index.holds(index.headerEnds, in: range) { return true }
            guard Index.holds(index.recordEnds, in: range) else { return false }
            switch follows {
            case .endOfRecord: return false
            case .field(let next, _, _): return next == name || record[next] != nil
            default: return true
            }
        }

        /// Where `count` UTF-16 units of UTF-8 text end; past the end of the file when they do not.
        /// A byte holds at most one unit, so the units cannot end before `count` bytes. The walk
        /// starts from the last stride mark at or before the end, so it reads fewer than two strides.
        private func end(ofCharacters count: Int, from start: Int) -> Int {
            guard start + count <= b.count else { return b.count + 1 }
            func unitsBefore(_ i: Int) -> Int {
                var u = index.units[i / Index.stride]
                for k in (i - i % Index.stride)..<i { u += Self.units(b[k]) }
                return u
            }
            let target = unitsBefore(start) + count
            let mark = Index.lowerBound(index.units, target + 1) - 1
            var i = Swift.max(start, mark * Index.stride)
            var left = target - unitsBefore(i)
            while i < b.count {
                let units = Self.units(b[i])
                if units > left { break }
                left -= units
                i += 1
            }
            return left > 0 ? b.count + 1 : i
        }

        /// Trimmed text: UTF-8, or Windows Latin-1 when it is not valid UTF-8.
        private func text(_ range: Range<Int>) -> String {
            var (lo, hi) = (range.lowerBound, range.upperBound)
            while lo < hi, Self.isSpace(b[lo]) { lo += 1 }
            while hi > lo, Self.isSpace(b[hi - 1]) { hi -= 1 }
            let part = b[lo..<hi]
            return String(bytes: part, encoding: .utf8) ?? String(bytes: part, encoding: .windowsCP1252)
                ?? String(bytes: part, encoding: .isoLatin1) ?? ""
        }
    }
}
