import SwiftUI

/// The station in Log Entry as QRZ describes it: photo, name, address, path, confirmations and biography.
/// A call typed here goes into Log Entry too.
struct ProfilePanelView: View {
    let model: ProfileModel
    let entry: LogEntryModel
    var useMiles = true
    /// Why the callbook could not answer, when it could not.
    var problem: () async -> String? = { nil }
    @State private var trouble: String?
    @Environment(\.loggerHostTitle) private var host

    /// Always the station in Log Entry, and nobody once that is cleared.
    private var shown: CallsignInfo? { entry.info }

    var body: some View {
        GeometryReader { g in
            LoggerPanelFrame(scrolls: true) {
                LoggerCard("QRZ Profile", icon: "person.text.rectangle.fill", detail: host == nil ? shown?.source : nil) {
                    if let page = (shown?.callsign).flatMap(ProfileModel.page) {
                        Link(destination: page) { Label("QRZ.com", systemImage: "arrow.up.right.square") }.font(LoggerStyle.text(12, .bold))
                    }
                } content: {
                    LoggerField("Callsign", text: Binding(get: { entry.call }, set: { entry.type(call: $0) }), prompt: "", size: 22)
                    if let trouble { LoggerNote(trouble, kind: .warning) }
                    if let info = shown {
                        if g.size.width >= 520 {
                            HStack(alignment: .top, spacing: 16) {
                                photo(info).frame(width: g.size.width * 0.42)
                                details(info)
                            }
                        } else {
                            photo(info).frame(maxHeight: max(160, g.size.height * 0.45))
                            details(info)
                        }
                        biography(info)
                    } else if entry.isLookingUp {
                        LoggerNote("Looking up \(entry.call)…")
                    } else if !entry.call.trimmed.isEmpty {
                        LoggerNote("Nothing found for \(entry.call) yet")
                    } else if host == nil {
                        LoggerNote("Type a callsign here or in Log Entry. Either one fills both.")
                    }
                }
            }
        }
        .task(id: entry.info) {
            await model.show(entry.info)
            trouble = await problem()
        }
    }

    private func photo(_ info: CallsignInfo) -> some View {
        AsyncImage(url: info.imageUrl) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(LoggerStyle.line, lineWidth: 1))
            } else {
                Image(systemName: "person.fill").font(.system(size: 44)).foregroundStyle(LoggerStyle.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        // A new view for each station: the same one goes on showing the last picture until the next arrives, or for good if none does.
        .id([info.callsign, info.imageUrl?.absoluteString])
        .frame(maxWidth: .infinity)
        .accessibilityLabel(info.imageUrl == nil ? "No photo" : "Photo from \(info.callsign)'s QRZ page")
    }

    @ViewBuilder private func details(_ i: CallsignInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: i.callsign).font(LoggerStyle.text(26, .heavy)).foregroundStyle(LoggerStyle.blue)
                Text(verbatim: [i.name ?? "No name on file", i.nickname.map { "“\($0)”" }].compactMap(\.self).joined(separator: "  ")).font(LoggerStyle.text(16, .bold))
                if let note = i.compoundNote { LoggerNote(note, kind: .warning) }
            }
            if i.acceptsLotw != nil || i.acceptsEqsl != nil || i.acceptsCard != nil {
                HStack(spacing: 6) {
                    confirms("LoTW", i.acceptsLotw)
                    confirms("eQSL", i.acceptsEqsl)
                    confirms("Card", i.acceptsCard)
                }
            }
            if let here = entry.home().position, let there = i.position {
                let path = PathTo(from: here, to: there)
                HStack(spacing: 20) {
                    LoggerStat("Short path", "\(Int(path.bearing.rounded()) % 360)°")
                    LoggerStat("Long path", "\(Int(path.longPath.rounded()) % 360)°")
                    LoggerStat(i.isApproximate ? "About" : "Distance", path.distanceText(miles: useMiles))
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 5) {
                row("Address", Self.address(i))
                row("County", i.county)
                row("Country", i.country)
                row("Grid", i.grid)
                row("Position", i.isApproximate ? nil : i.position.map(Self.position))
                row("Zones", [i.cqZone.map { "CQ \($0)" }, i.ituZone.map { "ITU \($0)" }, i.dxcc.map { "DXCC \($0)" }].compactMap(\.self).joined(separator: "  ·  "))
                row("License", i.licenseClass)
                row("QSL via", i.qslManager)
                row("Email", i.email)
                row("Born", i.born.map(String.init))
                row("Also", i.aliases.joined(separator: ", "))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder private func biography(_ info: CallsignInfo) -> some View {
        if let text = model.biography(of: info) {
            Divider()
            Text("Biography").font(LoggerStyle.text(13, .heavy)).accessibilityAddTraits(.isHeader)
            Text(verbatim: text).font(LoggerStyle.text(12.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } else if model.isReadingBiography {
            LoggerNote("Reading the biography…")
        }
    }

    /// A blank on QRZ is not a no, so it shows nothing.
    @ViewBuilder private func confirms(_ name: String, _ accepts: Bool?) -> some View {
        if let accepts {
            LoggerPill(accepts ? "✓ \(name)" : "No \(name)", color: accepts ? LoggerStyle.blue : LoggerStyle.gray)
        }
    }

    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
        if let value = value?.nonBlank {
            GridRow {
                Text(label).font(LoggerStyle.text(11.5, .semibold)).foregroundStyle(LoggerStyle.secondary)
                Text(verbatim: value).font(LoggerStyle.text(13, .bold)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func address(_ i: CallsignInfo) -> String? {
        let town = [i.qth, i.postalCode?.nonBlank].compactMap(\.self).joined(separator: " ").nonBlank
        return [i.street?.nonBlank, town].compactMap(\.self).joined(separator: "\n").nonBlank
    }

    static func position(_ p: Maidenhead.Point) -> String {
        String(format: "%.2f° %@, %.2f° %@", abs(p.latitude), p.latitude < 0 ? "S" : "N", abs(p.longitude), p.longitude < 0 ? "W" : "E")
    }
}
