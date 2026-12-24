import Foundation
import Observation

/// The QRZ Profile panel: who the station in Log Entry is. The last one stays after its contact is
/// logged, until another call is typed.
@Observable @MainActor
final class ProfileModel {
    private(set) var info: CallsignInfo?
    private(set) var biography: String?
    private(set) var isReadingBiography = false

    private let readBiography: @Sendable (String) async -> String?

    init(biography: @escaping @Sendable (String) async -> String?) { readBiography = biography }

    /// Shows a station and reads its biography, when it has one. Nil, once the entry is cleared or has another call, shows nothing.
    func show(_ new: CallsignInfo?) async {
        guard let new else { return (info, biography, isReadingBiography) = (nil, nil, false) }
        if new.callsign != info?.callsign { biography = nil }
        info = new
        guard new.hasBiography, biography == nil else { return isReadingBiography = false }
        isReadingBiography = true
        let text = await readBiography(new.callsign)
        guard info?.callsign == new.callsign else { return }
        (biography, isReadingBiography) = (text, false)
    }

    /// The biography, if it is this station's.
    func biography(of station: CallsignInfo) -> String? { station.callsign == info?.callsign ? biography : nil }

    /// The station's page on QRZ, which lists only the home call.
    static func page(for callsign: String) -> URL? {
        let call = CallsignHelper.baseCall(callsign.trimmed.uppercased())
        guard !call.isEmpty, call.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return URL(string: "https://www.qrz.com/db/\(call)")
    }
}
