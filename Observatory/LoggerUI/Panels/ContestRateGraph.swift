import SwiftUI

/// The rate now: contacts a minute, and the same an hour.
struct ContestRateNow: View {
    let perMinute: Double

    var body: some View {
        let rate = perMinute.formatted(.number.precision(.fractionLength(1))), hourly = (perMinute * 60).formatted(.number.precision(.fractionLength(0)))
        VStack(alignment: .trailing, spacing: 0) {
            Text(rate).font(LoggerStyle.text(22, .heavy)).monospacedDigit() + Text(" / min").font(LoggerStyle.text(13, .bold))
            Text("\(hourly) / h, last 10 min").font(LoggerStyle.text(11, .semibold)).monospacedDigit().opacity(0.75)
        }
        .lineLimit(1)
        .fixedSize()
        .help("Contacts a minute over the last ten minutes, without duplicates")
        .accessibilityElement()
        .accessibilityLabel("Rate over the last ten minutes")
        .accessibilityValue("\(rate) contacts a minute, \(hourly) an hour")
    }
}

extension View {
    /// Puts the rate graph under this view, once the panel has the room for it. It is the last thing in its column
    /// and there only when all of it fits, so it neither moves nor covers anything. `space` names the coordinate
    /// space of everything in the panel; without one this view is at the top.
    func contestRateBelow(_ service: ContestService, _ session: ContestSession, in space: String? = nil) -> some View {
        modifier(ContestRateBelow(service: service, session: session, space: space))
    }
}

private struct ContestRateBelow: ViewModifier {
    let service: ContestService
    let session: ContestSession
    let space: String?
    /// The visible height of the panel, and where this view ends in it. The graph changes neither of them.
    @State private var room = CGSize.zero
    @Environment(\.loggerHostTitle) private var host

    func body(content: Content) -> some View {
        VStack(spacing: LoggerStyle.gap) {
            content.onGeometryChange(for: CGSize.self) { [space] g in
                CGSize(width: g.bounds(of: .scrollView)?.height ?? 0, height: space.map { g.frame(in: .named($0)).maxY } ?? g.size.height)
            } action: { room = $0 }
            // A problem stands above everything and takes some of the room.
            if service.problem == nil, let height = ContestRateGraph.height(visible: room.width, used: room.height, hosted: host != nil && LoggerStyle.scheme != nil) {
                ContestRateCard(service: service, session: session, height: height)
            }
        }
    }
}

private struct ContestRateCard: View {
    let service: ContestService
    let session: ContestSession
    let height: CGFloat
    @AppStorage(ContestRateStep.key) private var step = ContestRateStep.five

    var body: some View {
        // Read here, so that the log is gone through again when it changes and not with the clock.
        let log = ContestRateLog(service.contacts, startedAt: session.startedAt)
        LoggerCard("Rate", icon: "chart.bar.fill", fill: LoggerStyle.blue) {
            HStack(spacing: 4) {
                Text("Contacts every")
                ForEach(ContestRateStep.allCases, id: \.self) { choice($0) }
                Text("min")
            }
            .font(LoggerStyle.text(11, .semibold)).lineLimit(1)
        } content: {
            // Steps begin on the minute.
            TimelineView(.everyMinute) { _ in
                ContestRateGraph(log: log, step: step, now: service.now).equatable().frame(height: height)
            }
        }
    }

    private func choice(_ s: ContestRateStep) -> some View {
        Button { step = s } label: {
            Text(String(s.rawValue)).font(LoggerStyle.text(11, .heavy)).padding(.horizontal, 7).frame(height: 18)
                .foregroundStyle(s == step ? (LoggerStyle.scheme == nil ? LoggerStyle.blue : .black) : .white)
                .background(s == step ? ContestRateGraph.color : .white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(s.rawValue) minutes")
        .accessibilityAddTraits(s == step ? .isSelected : [])
    }
}

/// A bar for the contacts of each 5 or 10 minutes, the newest on the right.
struct ContestRateGraph: View, Equatable {
    let log: ContestRateLog
    let step: ContestRateStep
    /// When the running step began. It changes with each step, so the graph is not redrawn between.
    let stepStart: Date

    init(log: ContestRateLog, step: ContestRateStep, now: Date) {
        self.log = log.made(by: now)
        self.step = step
        stepStart = log.bars(step, count: 1, now: now)[0].start
    }

    /// The card is blue with white text, until a color scheme makes it plain.
    static var color: Color { LoggerStyle.scheme?.accent ?? .white }
    private static let gap: CGFloat = 2, scaleWidth: CGFloat = 20, timeHeight: CGFloat = 13

    /// The height the graph may have so that its card ends in the visible part of the panel; nil when that is too little.
    /// `hosted` is for a card of Lyra Glass, whose sections have no edges of their own.
    nonisolated static func height(visible: CGFloat, used: CGFloat, hosted: Bool) -> CGFloat? {
        // The gap above, the title's row and the space under it, then the card's and the window's edges.
        let around: CGFloat = hosted ? 12 + 18 + 8 : 12 + 24 + 10 + 28 + 24
        let free = visible - used - around
        return free < 62 ? nil : min(free, 130)
    }

    var body: some View { GeometryReader { g in plot(g.size) } }

    /// An hour of five minute steps, or two of ten, and more where a bar would get wider than it need be.
    static func count(width: CGFloat) -> Int { min(max(12, Int(width / 24)), 36) }

    /// The log has only what was made by now, so the running step is counted to its end.
    func bars(_ count: Int) -> [ContestRateBar] { log.bars(step, count: count, now: stepStart + step.seconds - 1) }

    private func plot(_ size: CGSize) -> some View {
        let width = size.width - Self.scaleWidth, height = max(1, size.height - Self.timeHeight)
        let bars = bars(Self.count(width: width)), top = ContestRateBar.top(bars)
        let slot = width / CGFloat(bars.count)
        return ZStack(alignment: .topLeading) {
            ForEach([top, top / 2, 0], id: \.self) { n in
                let y = height * (1 - CGFloat(n) / CGFloat(top))
                Rectangle().fill(.white.opacity(n == 0 ? 0.4 : 0.16)).frame(width: width, height: 1).offset(x: Self.scaleWidth, y: y)
                Text(String(n)).monospacedDigit().frame(width: Self.scaleWidth - 5, height: 12, alignment: .trailing).offset(y: y - 6)
            }
            .accessibilityHidden(true)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(bars) { bar in
                    UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                        .fill(Self.color.opacity(bar.isRunning ? 0.45 : 1))
                        .frame(width: min(slot - Self.gap, 24), height: height * CGFloat(bar.count) / CGFloat(top))
                        .frame(width: slot, height: height, alignment: .bottom)
                        .contentShape(Rectangle())
                        .help("\(bar.time): \(bar.text)")
                        .accessibilityElement()
                        .accessibilityLabel(bar.time)
                        .accessibilityValue(bar.text)
                }
            }
            .offset(x: Self.scaleWidth)
            ForEach(Array(bars.enumerated()), id: \.element.id) { i, bar in
                if Self.isMarked(bar, step), CGFloat(i) * slot + 28 <= width {
                    Text(UtcTime.hhmm(bar.start)).monospacedDigit().fixedSize().offset(x: Self.scaleWidth + CGFloat(i) * slot, y: height + 2)
                }
            }
            .accessibilityHidden(true)
        }
        .font(LoggerStyle.text(10, .semibold))
        .foregroundStyle(.white.opacity(0.75))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Contacts in each \(step.rawValue) minutes")
    }

    /// The bars with their time under them: each half hour of five minute steps, each hour of ten.
    private static func isMarked(_ bar: ContestRateBar, _ step: ContestRateStep) -> Bool {
        UtcTime.components(bar.start).minute % (step == .five ? 30 : 60) == 0
    }
}
