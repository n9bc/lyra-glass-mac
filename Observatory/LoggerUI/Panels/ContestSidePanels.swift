import SwiftUI

/// The contest window with the radio's spots on its band map.
struct ContestFollowingSpots: View {
    let services: LoggerServices

    var body: some View { ContestPanelView(model: services.contestEntry, spots: services.spots.heardLately,
                                               knownCalls: KnownCallsCard(model: services.knownCalls, settings: services.settingsModel)) }
}

/// The running contest's score on its own.
struct ContestScorePanelView: View {
    let service: ContestService
    /// Answers the question of a stale session.
    var entry: ContestEntryModel? = nil
    let openContest: () -> Void

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            if service.isIdle, service.isStale, let entry {
                ContestEarlierCard(title: "Contest Score", icon: "trophy.fill", model: entry)
            } else if let session = service.session, service.definition != nil {
                VStack(alignment: .leading, spacing: LoggerStyle.gap) {
                    ContestScoreCard(service: service, session: session, title: "Contest Score")
                    LoggerNote(session.label)
                }
                .contestRateBelow(service, session)
            } else {
                NoContestCard(title: "Contest Score", icon: "trophy.fill", openContest: openContest)
            }
        }
    }
}

/// The running contest's multipliers on their own: worked and still needed, band by band.
struct ContestMultPanelView: View {
    let model: ContestEntryModel
    let openContest: () -> Void

    var body: some View {
        let service = model.service
        LoggerPanelFrame(scrolls: true) {
            if service.isIdle, service.isStale {
                ContestEarlierCard(title: "Multipliers", icon: "square.grid.3x3.fill", model: model)
            } else if let session = service.session, let definition = service.definition {
                ContestMultCard(service: service, session: session, definition: definition, band: model.band)
            } else {
                NoContestCard(title: "Multipliers", icon: "square.grid.3x3.fill", openContest: openContest)
            }
        }
    }
}

/// In place of the figures of a weekly contest's earlier session. Contest Entry may not be on show, so it can be answered here too.
private struct ContestEarlierCard: View {
    let title: String
    let icon: String
    let model: ContestEntryModel

    var body: some View {
        LoggerCard(title, icon: icon) {
            LoggerNote("This is still the earlier session. Contest Entry asks whether to go on with it.")
            ContestStaleAnswers(model: model)
        }
    }
}

private struct NoContestCard: View {
    let title: String
    let icon: String
    let openContest: () -> Void

    var body: some View {
        LoggerCard(title, icon: icon) {
            LoggerNote("No contest is running. Start one in Contest Entry and this fills in as you log.")
            Button("Open Contest Entry", action: openContest).buttonStyle(.loggerBold())
        }
    }
}

/// What is on the contest calendar now and in the days ahead.
struct ContestCalendarPanelView: View {
    let info: DxInfoModel
    @Environment(\.loggerHostTitle) private var host
    @AppStorage("contestCalendarDays") private var days = 7

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                let now = info.now(), contests = info.upcoming(days: days), live = contests.filter { $0.isLive(at: now) }
                LoggerCard("Contests", icon: "calendar", detail: live.isEmpty || host != nil ? nil : "\(live.count) on now") {
                    HStack(spacing: 6) { ForEach([3, 7, 14], id: \.self) { d in LoggerChip("\(d) days", isOn: days == d) { days = d } } }
                    if let p = info.problems["Contests"] { LoggerNote(p, kind: .warning) }
                    if contests.isEmpty { LoggerNote("No contests in the next \(days) days, or none read yet.") }
                    VStack(spacing: 6) {
                        ForEach(live.sorted { $0.end < $1.end }) { row($0, now) }
                        ForEach(contests.filter { !$0.isLive(at: now) }) { row($0, now) }
                    }
                    LoggerNote("From the WA7BNM Contest Calendar, which lists about a week ahead.")
                }
            }
        }
    }

    @ViewBuilder private func row(_ c: ContestEvent, _ now: Date) -> some View {
        let line = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: c.name).font(LoggerStyle.text(13.5, .bold))
                Text(verbatim: "\(Self.utc(c.start)) to \(Self.utc(c.end)) UTC  ·  \(c.mode)")
                    .font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary)
                Text(verbatim: "\(Self.local(c.start)) to \(Self.local(c.end)) here").font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if c.isLive(at: now) {
                LoggerPill("On now, \(c.timeLeft(at: now)) left", color: LoggerStyle.blue)
            } else if c.startsSoon(at: now) {
                LoggerPill("Within a day", color: LoggerStyle.gray)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
        if let url = CallsignInfo.webAddress(c.url) {
            Link(destination: url) { line.contentShape(Rectangle()) }.buttonStyle(.plain).help("Open the rules in your browser")
        } else {
            line
        }
    }

    static func utc(_ d: Date) -> String { d.formatted(Date.FormatStyle(timeZone: .gmt).weekday().hour(.twoDigits(amPM: .omitted)).minute()) }
    static func local(_ d: Date) -> String { d.formatted(Date.FormatStyle().weekday().hour().minute()) }
}
