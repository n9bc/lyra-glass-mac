import Foundation

/// Reads the flat records callbook services answer with: the text of each element inside the
/// first `<record>`, by lower-case name. Namespaces are ignored, and external entities are never
/// fetched.
enum XmlFields {
    /// Nil when the text is not XML; empty when it has no such record.
    static func read(_ data: Data, record: String) -> [String: String]? {
        let reader = Reader(record: record.lowercased())
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { return nil }
        return reader.fields
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let record: String
        var fields: [String: String] = [:]
        private var inside = false
        private var done = false
        private var text = ""

        init(record: String) { self.record = record }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            if name.lowercased() == record, !done { inside = true }
            text = ""
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let name = name.lowercased()
            if name == record { (inside, done) = (false, true) } else if inside, let value = text.nonBlank { fields[name] = value }
            text = ""
        }
    }
}
