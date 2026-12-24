import AppKit
import SwiftUI

/// One logger panel as the console's tools list it: the tool name, and its window.
struct LoggerPanel {
    let name: String
    let title: String
    let id: String
    let defaultSize: NSSize
    let minSize: NSSize
    let view: @MainActor (LoggerServices) -> AnyView
    var visibility: (@MainActor (LoggerServices, Bool) -> Void)?
}

/// Every logger panel, in tools order. A new panel is one entry here.
enum LoggerPanels {
    @MainActor static let all: [LoggerPanel] = [
        LoggerPanel(name: "Log", title: "Log Entry", id: "logentry",
                    defaultSize: NSSize(width: 560, height: 560), minSize: NSSize(width: 480, height: 420),
                    view: { s in
                        AnyView(LogEntryPanelView(model: s.logEntry, glanceFor: { [awardBook = s.awardBook] in try? await awardBook.glance(typing: $0) },
                                                  glanceRule: s.awards.rule))
                    }),
        LoggerPanel(name: "QRZ Profile", title: "QRZ Profile", id: "qrzprofile",
                    defaultSize: NSSize(width: 460, height: 720), minSize: NSSize(width: 400, height: 480),
                    view: { s in
                        AnyView(ProfilePanelView(model: s.profile, entry: s.logEntry, useMiles: s.settings.current.station.useMiles,
                                                 problem: { await s.callbook.problem }))
                    }),
        LoggerPanel(name: "Log History", title: "Log History", id: "loghistory",
                    defaultSize: NSSize(width: 1120, height: 620), minSize: NSSize(width: 900, height: 480),
                    view: { s in
                        AnyView(LogHistoryPanelView(model: s.history, entry: s.logEntry,
                                                    exportSelected: { s.adif.exportAsking(ids: Set($0)) },
                                                    importFile: { s.openPanel("ADIF") },
                                                    retryUpload: { service, id in Task { await s.qsl.retryUpload([id], service) } }))
                    },
                    visibility: { $0.history.setShown($1) }),
        LoggerPanel(name: "WSJT-X", title: "WSJT-X Decodes", id: "wsjtx",
                    defaultSize: NSSize(width: 640, height: 640), minSize: NSSize(width: 560, height: 420),
                    view: { AnyView(WsjtxPanelView(model: $0.wsjtx)) }),
        LoggerPanel(name: "Spots", title: "Spots", id: "spots",
                    defaultSize: NSSize(width: 720, height: 600), minSize: NSSize(width: 560, height: 400),
                    view: { AnyView(SpotsPanelView(model: $0.spots)) },
                    visibility: { $0.spots.setShown($1) }),
        LoggerPanel(name: "Hot List", title: "Hot List and DX News", id: "hotlist",
                    defaultSize: NSSize(width: 640, height: 680), minSize: NSSize(width: 520, height: 420),
                    view: { AnyView(HotListPanelView(hotList: $0.hotList, info: $0.dxInfo)) },
                    visibility: { $0.dxInfo.setShown($1) }),
        LoggerPanel(name: "QSL", title: "QSL Uploads and Confirmations", id: "qsl",
                    defaultSize: NSSize(width: 640, height: 680), minSize: NSSize(width: 520, height: 440),
                    view: { AnyView(QslPanelView(model: $0.qsl)) }),
        LoggerPanel(name: "Coach", title: "DX Coach and Talk Points", id: "coach",
                    defaultSize: NSSize(width: 600, height: 680), minSize: NSSize(width: 480, height: 420),
                    view: { s in AnyView(CoachFollowingEntry(services: s)) }),
        LoggerPanel(name: "Heard Me", title: "Who Hears Me", id: "heardme",
                    defaultSize: NSSize(width: 600, height: 600), minSize: NSSize(width: 460, height: 380),
                    view: { s in AnyView(HeardMePanelView(model: s.heardMe, useMiles: s.settings.current.station.useMiles, settings: s.settingsModel)) }),
        LoggerPanel(name: "Openings", title: "Band Openings", id: "openings",
                    defaultSize: NSSize(width: 600, height: 600), minSize: NSSize(width: 460, height: 380),
                    view: { s in AnyView(OpeningsPanelView(model: s.openings, settings: s.settingsModel)) }),
        LoggerPanel(name: "Awards", title: "Awards", id: "awards",
                    defaultSize: NSSize(width: 780, height: 680), minSize: NSSize(width: 700, height: 560),
                    view: { AnyView(AwardsPanelView(model: $0.awards)) }),
        LoggerPanel(name: "Statistics", title: "Statistics", id: "statistics",
                    defaultSize: NSSize(width: 700, height: 680), minSize: NSSize(width: 520, height: 440),
                    view: { s in AnyView(StatisticsPanelView(model: s.statistics, openAwards: { s.openPanel("Awards") })) }),
        LoggerPanel(name: "Grid Tracker", title: "Grid Tracker", id: "gridtracker",
                    defaultSize: NSSize(width: 900, height: 560), minSize: NSSize(width: 560, height: 400),
                    view: { s in AnyView(GridTrackerPanelView(model: s.gridTracker, home: s.station.position, earth: s.earth)) }),
        LoggerPanel(name: "2D Map", title: "2D Map", id: "map2d",
                    defaultSize: NSSize(width: 960, height: 620), minSize: NSSize(width: 640, height: 440),
                    view: { s in AnyView(WorldMapPanelView(services: s, model: s.worldMap)) }),
        LoggerPanel(name: "Contests", title: "Contests", id: "contests",
                    defaultSize: NSSize(width: 520, height: 600), minSize: NSSize(width: 420, height: 360),
                    view: { AnyView(ContestCalendarPanelView(info: $0.dxInfo)) },
                    visibility: { $0.dxInfo.setShown($1, for: "Contests") }),
        LoggerPanel(name: "Contest Score", title: "Contest Score", id: "contestscore",
                    defaultSize: NSSize(width: 400, height: 280), minSize: NSSize(width: 340, height: 220),
                    view: { s in AnyView(ContestScorePanelView(service: s.contest, entry: s.contestEntry, openContest: { s.openPanel("Contest") })) }),
        LoggerPanel(name: "Multipliers", title: "Multipliers", id: "multipliers",
                    defaultSize: NSSize(width: 460, height: 520), minSize: NSSize(width: 360, height: 260),
                    view: { s in AnyView(ContestMultPanelView(model: s.contestEntry, openContest: { s.openPanel("Contest") })) }),
        LoggerPanel(name: "Contest", title: "Contest Entry", id: "contest",
                    defaultSize: NSSize(width: 900, height: 780), minSize: NSSize(width: 520, height: 480),
                    view: { AnyView(ContestFollowingSpots(services: $0)) },
                    visibility: { if !$1 { $0.contestEntry.endMessage() } }),
        LoggerPanel(name: "Devices", title: "Station Devices", id: "devices",
                    defaultSize: NSSize(width: 620, height: 680), minSize: NSSize(width: 480, height: 420),
                    view: { AnyView(DevicesFollowingEntry(services: $0)) }),
        LoggerPanel(name: "Log Care", title: "Log Care and Backups", id: "logcare",
                    defaultSize: NSSize(width: 620, height: 680), minSize: NSSize(width: 480, height: 420),
                    view: { s in s.logCare.map { AnyView(LogCarePanelView(model: $0)) } ?? AnyView(LoggerUnavailableView(error: LoggerInMemory())) }),
        LoggerPanel(name: "ADIF", title: "ADIF Import and Export", id: "adif",
                    defaultSize: NSSize(width: 540, height: 620), minSize: NSSize(width: 460, height: 400),
                    view: { AnyView(AdifPanelView(model: $0.adif, settings: $0.settingsModel)) }),
        LoggerPanel(name: "Log Settings", title: "Logger Settings", id: "logsettings",
                    defaultSize: NSSize(width: 680, height: 560), minSize: NSSize(width: 480, height: 400),
                    view: { s in
                        AnyView(LoggerSettingsPanelView(model: s.settingsModel, qsl: s.qsl, ai: s.ai, knownCalls: s.knownCalls, testLogin: s.testLogin, lyra: s.operatorStation.lyra))
                    }),
    ]

    /// The tool names, readable off the main actor.
    static let names = ["Log", "QRZ Profile", "Log History", "WSJT-X", "Spots", "Hot List", "QSL", "Coach", "Heard Me", "Openings", "Awards", "Statistics", "Grid Tracker", "2D Map", "Contests", "Contest Score",
                        "Multipliers", "Contest", "Devices", "Log Care", "ADIF", "Log Settings"]
}

extension NativePanels {
    /// Registers the logger's panels as console tools. `lyraStation` reads Lyra's own call and grid
    /// again when the engine reports a change.
    func installLogger(_ app: LoggerApp, lyraStation: (@MainActor () -> StationIdentity)? = nil) {
        if case .success(let services) = app.services {
            if let lyraStation { onStationChange = { [station = services.operatorStation] in station.lyra = lyraStation() } }
            services.openPanel = { [unowned self] name in if !openNames.contains(name) { toggle(name) } }
            // The log was set aside at launch: say so at once rather than leave an empty log unexplained.
            if services.rescuedLog != nil {
                DispatchQueue.main.async { services.openPanel("Log Care") }
            }
        }
        for p in LoggerPanels.all {
            register(p.name, PanelSpec(
                title: p.title, id: p.id, defaultSize: p.defaultSize, minSize: p.minSize,
                makeView: {
                    switch app.services {
                    case .success(let services): p.view(services)
                    case .failure(let error): AnyView(LoggerUnavailableView(error: error))
                    }
                },
                visibility: { open in
                    if case .success(let services) = app.services { p.visibility?(services, open) }
                },
                glass: true))
        }
    }
}

/// The coach's talk points follow the call being typed in Log Entry.
private struct CoachFollowingEntry: View {
    let services: LoggerServices

    var body: some View {
        let entry = services.logEntry
        CoachPanelView(ai: services.ai, coach: services.coach, settings: services.settingsModel) { o in
            services.coach.keepOrder(goingTo: o.band)
            services.spots.pick(o.spot)
        }
            .onAppear { services.ai.follow(entry) }
            .onChange(of: "\(entry.call)|\(entry.band)|\(entry.mode.mode)|\(entry.isLookingUp)") { services.ai.follow(entry) }
    }
}

/// The rotor offers the beam to the station in the log entry.
private struct DevicesFollowingEntry: View {
    let services: LoggerServices

    var body: some View {
        let entry = services.logEntry
        DevicesPanelView(model: services.devices, focusedCall: entry.call.nonBlank, focusedBearing: entry.path?.bearing,
                         focusedKm: entry.path?.km, home: entry.home().position)
    }
}

/// Backups need a log on disk.
struct LoggerInMemory: LocalizedError {
    var errorDescription: String? { "This log is kept in memory only, so it has no backups." }
}

/// Shown in place of every panel when the log could not be opened.
struct LoggerUnavailableView: View {
    let error: any Error

    var body: some View {
        LoggerPanelFrame {
            LoggerCard("The log could not be opened", icon: "externaldrive.badge.exclamationmark", tint: LoggerStyle.red) {
                LoggerNote(error.localizedDescription, kind: .problem)
                LoggerNote("Nothing can be logged until this is fixed. Quit Lyra and open it again after fixing it.")
            }
        }
    }
}
