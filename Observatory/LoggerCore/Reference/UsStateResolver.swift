import Foundation

/// The US state a contact counts for, as a two-letter code.
enum UsStateResolver {
    /// From the state field (code or name), else the QTH text, else the entity for Alaska and
    /// Hawaii. The country must be one of the three US entities: a "TX" in a Japanese address is
    /// not Texas.
    static func resolve(state: String?, qth: String?, country: String?) -> String? {
        let entity = country?.uppercased()
        guard let entity, ["UNITED STATES", "ALASKA", "HAWAII"].contains(entity) else { return nil }
        if let code = fromState(state) ?? fromQth(qth) { return code }
        return entity == "UNITED STATES" ? nil : names[entity]
    }

    private static func fromState(_ field: String?) -> String? {
        guard let s = field?.nonBlank?.uppercased() else { return nil }
        return codes.contains(s) ? s : names[s]
    }

    private static func fromQth(_ qth: String?) -> String? {
        guard let text = qth?.nonBlank?.uppercased() else { return nil }
        let words = text.split { $0 == "," || $0 == "/" || $0.isWhitespace }.map(String.init)
        if let code = words.first(where: codes.contains) { return code }
        return longestFirst.first { text.contains($0) }.flatMap { names[$0] }
    }

    private static let names = [
        "ALABAMA": "AL", "ALASKA": "AK", "ARIZONA": "AZ", "ARKANSAS": "AR", "CALIFORNIA": "CA",
        "COLORADO": "CO", "CONNECTICUT": "CT", "DELAWARE": "DE", "FLORIDA": "FL", "GEORGIA": "GA",
        "HAWAII": "HI", "IDAHO": "ID", "ILLINOIS": "IL", "INDIANA": "IN", "IOWA": "IA",
        "KANSAS": "KS", "KENTUCKY": "KY", "LOUISIANA": "LA", "MAINE": "ME", "MARYLAND": "MD",
        "MASSACHUSETTS": "MA", "MICHIGAN": "MI", "MINNESOTA": "MN", "MISSISSIPPI": "MS", "MISSOURI": "MO",
        "MONTANA": "MT", "NEBRASKA": "NE", "NEVADA": "NV", "NEW HAMPSHIRE": "NH", "NEW JERSEY": "NJ",
        "NEW MEXICO": "NM", "NEW YORK": "NY", "NORTH CAROLINA": "NC", "NORTH DAKOTA": "ND", "OHIO": "OH",
        "OKLAHOMA": "OK", "OREGON": "OR", "PENNSYLVANIA": "PA", "RHODE ISLAND": "RI", "SOUTH CAROLINA": "SC",
        "SOUTH DAKOTA": "SD", "TENNESSEE": "TN", "TEXAS": "TX", "UTAH": "UT", "VERMONT": "VT",
        "VIRGINIA": "VA", "WASHINGTON": "WA", "WEST VIRGINIA": "WV", "WISCONSIN": "WI", "WYOMING": "WY",
    ]
    private static let codes = Set(names.values)
    /// So that "West Virginia" is not read as Virginia, nor "Arkansas" as Kansas.
    private static let longestFirst = names.keys.sorted { ($1.count, $0) < ($0.count, $1) }
}
