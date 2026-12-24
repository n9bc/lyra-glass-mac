import Foundation

/// Every ADIF field with no typed home on the QSO (SAT_NAME, PROP_MODE, POTA_REF, CNTY, IOTA...),
/// kept in the order it arrived so an export gives back what an import took. Names match in any
/// case, as ADIF requires; a name keeps the spelling it was first stored under.
struct AdifExtra: Equatable, Sendable, ExpressibleByDictionaryLiteral, Sequence {
    struct Field: Equatable, Sendable, Codable {
        var name: String
        var value: String
    }

    private(set) var fields: [Field] = []

    init() {}
    init(dictionaryLiteral elements: (String, String)...) {
        for (n, v) in elements { self[n] = v }
    }

    var isEmpty: Bool { fields.isEmpty }
    var count: Int { fields.count }

    subscript(name: String) -> String? {
        get { fields.first { $0.name.equalsIgnoringCase(name) }?.value }
        set {
            if let i = fields.firstIndex(where: { $0.name.equalsIgnoringCase(name) }) {
                if let newValue { fields[i].value = newValue } else { fields.remove(at: i) }
            } else if let newValue {
                fields.append(Field(name: name, value: newValue))
            }
        }
    }

    /// The value trimmed, a blank one counting as absent.
    func trimmed(_ name: String) -> String? { self[name]?.nonBlank }

    func makeIterator() -> IndexingIterator<[Field]> { fields.makeIterator() }
}

extension AdifExtra: Codable {
    init(from decoder: any Decoder) throws {
        fields = try decoder.singleValueContainer().decode([Field].self)
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(fields)
    }
}
