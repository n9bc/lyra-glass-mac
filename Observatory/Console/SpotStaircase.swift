import AppKit

/// Spot label widths from the font the label is drawn in, flag and padding included.
enum SpotLabelMetrics {
    /// The label's text: 11 pt semibold monospaced, as `SpectrumOverlayControls` draws it.
    nonisolated static let fontSize: CGFloat = 11
    /// 5 pt either side inside the border, and the 1 pt border.
    nonisolated static let horizontalPadding: CGFloat = 12

    /// The text a label shows: the flag, a space, the call or name.
    nonisolated static func text(label: String, flag: String?) -> String {
        flag.map { "\($0) \(label)" } ?? label
    }

    /// Made once. Optional because AppKit has been seen to hand back no font, against its own
    /// signature: measuring with that raised an exception and took the app down.
    nonisolated(unsafe) private static let font: NSFont? = .monospacedSystemFont(ofSize: fontSize, weight: .semibold)
    /// Measured text widths. The overlay asks on every redraw, for the same few labels.
    nonisolated(unsafe) private static let widths = NSCache<NSString, NSNumber>()

    nonisolated static func width(label: String, flag: String?) -> CGFloat {
        let text = text(label: label, flag: flag) as NSString
        if let known = widths.object(forKey: text) { return known.doubleValue }
        guard let font else { return ceil(CGFloat(text.length) * fontSize * 0.62) + horizontalPadding }
        let width = ceil(text.size(withAttributes: [.font: font]).width) + horizontalPadding
        widths.setObject(NSNumber(value: Double(width)), forKey: text)
        return width
    }
}

/// One spot label to place: its centre on the frequency axis and its measured width.
struct SpotLabelItem: Equatable, Sendable {
    var id: String
    var x: CGFloat
    var width: CGFloat
    var isLandmark: Bool
    var worked: Bool
    /// When the spot last arrived (ms since the epoch); older spots give way first after worked ones.
    var addedMs: Int64
}

/// Where each label went: its step, or the overflow count.
struct SpotLabelPlacement: Equatable, Sendable {
    var steps: [String: Int] = [:]
    /// Labels with no room, in the order they gave way.
    var overflow: [String] = []
}

/// The staircase: spot labels step down, at most `maxSteps` steps, so no two overlap.
enum SpotStaircase {
    nonisolated static let maxSteps = 5
    /// The first step's top (just under the band-plan strip) and each step's height.
    nonisolated static let firstStepY: CGFloat = 26
    nonisolated static let stepHeight: CGFloat = 18

    nonisolated static func stepY(_ step: Int) -> CGFloat { firstStepY + CGFloat(step) * stepHeight }

    /// The steps a spectrum pane this tall has room for, at most `maxSteps`.
    nonisolated static func stepCount(paneHeight: CGFloat) -> Int {
        guard paneHeight.isFinite else { return maxSteps }
        return min(maxSteps, max(0, Int(((paneHeight - firstStepY) / stepHeight).rounded(.down))))
    }

    /// First-fit by frequency: each label takes the highest step where it clears the labels
    /// already there by `gap`. When a label finds no step free, the label in its crowd (it and the
    /// labels it overlaps) that gives way first goes to the overflow and the staircase is laid
    /// again, until every remaining label has a step.
    /// `topStepEndsAt`: the top step's room ends here (the overflow count's corner).
    nonisolated static func place(_ items: [SpotLabelItem], steps: Int, maxLabels: Int,
                                  gap: CGFloat = 2, topStepEndsAt: CGFloat = .infinity) -> SpotLabelPlacement {
        var placement = SpotLabelPlacement()
        var kept = items.sorted(by: { $0.x < $1.x })
        // Over the maximum (landmarks not counted; 0 = none), spots give way in the same order.
        let spots = items.filter { !$0.isLandmark }
        if maxLabels > 0, spots.count > maxLabels {
            let away = spots.sorted(by: givesWayBefore).prefix(spots.count - maxLabels).map(\.id)
            placement.overflow = away
            kept.removeAll { away.contains($0.id) }
        }
        while true {
            let (laid, stuck) = firstFit(kept, steps: steps, gap: gap, topStepEndsAt: topStepEndsAt)
            guard let stuck else {
                placement.steps = laid
                return placement
            }
            // Only labels already laid can be what blocks it.
            let crowd = kept.filter { ($0.id == stuck.id || laid[$0.id] != nil) && overlaps($0, stuck, gap: gap) }
            let yielder = crowd.min(by: givesWayBefore)!
            placement.overflow.append(yielder.id)
            kept.removeAll { $0.id == yielder.id }
        }
    }

    /// Worked spots give way first, then the oldest; landmarks last of all.
    nonisolated static func givesWayBefore(_ a: SpotLabelItem, _ b: SpotLabelItem) -> Bool {
        if a.isLandmark != b.isLandmark { return !a.isLandmark }
        if a.worked != b.worked { return a.worked }
        if a.addedMs != b.addedMs { return a.addedMs < b.addedMs }
        return a.id < b.id
    }

    private nonisolated static func overlaps(_ a: SpotLabelItem, _ b: SpotLabelItem, gap: CGFloat) -> Bool {
        abs(a.x - b.x) < (a.width + b.width) / 2 + gap
    }

    /// The steps of `sorted` (by x), or the first label that found no step free.
    private nonisolated static func firstFit(_ sorted: [SpotLabelItem], steps: Int, gap: CGFloat,
                                             topStepEndsAt: CGFloat) -> ([String: Int], SpotLabelItem?) {
        var laid: [String: Int] = [:]
        var rightEdge = Array(repeating: -CGFloat.infinity, count: max(steps, 0))
        for item in sorted {
            let left = item.x - item.width / 2
            let right = item.x + item.width / 2
            guard let step = rightEdge.indices.first(where: { step in
                left > rightEdge[step] + gap && (step > 0 || right + gap < topStepEndsAt)
            }) else { return (laid, item) }
            laid[item.id] = step
            rightEdge[step] = right
        }
        return (laid, nil)
    }
}

/// A country flag from an ISO-2 code: its two regional indicator symbols.
enum SpotFlag {
    /// Nil unless `iso` is exactly two ASCII letters.
    nonisolated static func emoji(iso: String) -> String? {
        let letters = Array(iso.uppercased().unicodeScalars)
        guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0.value) }) else { return nil }
        let base: UInt32 = 0x1F1E6 - 65   // REGIONAL INDICATOR SYMBOL LETTER A
        var s = ""
        for l in letters { s.unicodeScalars.append(Unicode.Scalar(base + l.value)!) }
        return s
    }
}
