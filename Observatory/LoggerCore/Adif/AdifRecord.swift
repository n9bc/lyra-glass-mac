import Foundation

/// The fields of one ADIF record, in the order they came. Names are upper case; a lookup accepts
/// any case.
struct AdifRecord: Equatable, Sendable {
    struct Field: Equatable, Sendable {
        var name: String
        var value: String
    }

    private(set) var fields: [Field] = []

    init() {}
    init(_ fields: [(String, String)]) {
        for (name, value) in fields { self[name] = value }
    }

    /// Setting a field that is already here replaces its value and keeps its place.
    subscript(name: String) -> String? {
        get {
            let name = name.uppercased()
            return fields.first { $0.name == name }?.value
        }
        set {
            let name = name.uppercased()
            if let i = fields.firstIndex(where: { $0.name == name }) {
                if let newValue { fields[i].value = newValue } else { fields.remove(at: i) }
            } else if let newValue {
                fields.append(Field(name: name, value: newValue))
            }
        }
    }

    /// Adds a field unless it is blank or the record already has one by that name.
    mutating func add(_ name: String, _ value: String?) {
        guard let value, !value.isEmpty, self[name] == nil else { return }
        fields.append(Field(name: name.uppercased(), value: value))
    }

    /// Removes a field and returns its value.
    mutating func take(_ name: String) -> String? {
        guard let i = fields.firstIndex(where: { $0.name == name.uppercased() }) else { return nil }
        return fields.remove(at: i).value
    }

    /// Removes a field only when `read` understands its value, so that one it does not understand
    /// is still here to be kept as it came.
    mutating func take<T>(_ name: String, _ read: (String) -> T?) -> T? {
        guard let value = self[name], let result = read(value) else { return nil }
        self[name] = nil
        return result
    }

    /// The record as ADIF text, ending with `<EOR>`. Lengths count UTF-8 bytes, which is how most
    /// programs, TQSL among them, read them.
    var text: String {
        var s = ""
        for f in fields { s += Self.text(f.name, f.value) }
        return s + "<EOR>"
    }

    static func text(_ name: String, _ value: String) -> String { "<\(name):\(value.utf8.count)>\(value)" }
}
