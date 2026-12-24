import CoreGraphics
import Foundation

// The CW Skim panel's Live tab (CONTEXT.md: CW Skim panel, Skim row): pure layout math.
// Frequency runs vertically, high at the top, over a slice of the skim span that follows the VFO.

/// The part of the skim span the Live tab shows.
struct CwSkimSlice: Equatable, Sendable {
    var centreHz: Double
    var widthHz: Double
    var lowHz: Double { centreHz - widthHz / 2 }
    var highHz: Double { centreHz + widthHz / 2 }
}

/// A run of a Skim row's text: a spotted callsign (drawn in the Skim colour) or anything else.
struct CwSkimTextRun: Equatable, Sendable {
    var text: String
    var isCall: Bool
}

enum CwSkimLive {
    static let defaultWidthHz = 5_000.0
    static let minWidthHz = 1_000.0
    static let maxWidthHz = 20_000.0
    /// A row dims after 30 s of silence and goes after 2 minutes (CONTEXT.md: Skim row).
    static let dimAfterMs: Int64 = 30_000
    static let goneAfterMs: Int64 = 120_000
    static let dimOpacity = 0.4

    /// `offsetHz` is the operator's drag away from the VFO, so the slice follows the VFO.  The
    /// slice stays inside the skim span, or centres on it when the span is the narrower.
    static func slice(vfoHz: Double, offsetHz: Double, widthHz: Double,
                      spanLowHz: Double, spanHighHz: Double) -> CwSkimSlice {
        let w = min(max(widthHz, minWidthHz), maxWidthHz)
        var c = vfoHz + offsetHz
        if spanHighHz - spanLowHz <= w {
            c = (spanLowHz + spanHighHz) / 2
        } else {
            c = min(max(c, spanLowHz + w / 2), spanHighHz - w / 2)
        }
        return CwSkimSlice(centreHz: c, widthHz: w)
    }

    static func y(hz: Double, slice: CwSkimSlice, height: CGFloat) -> CGFloat {
        CGFloat((slice.highHz - hz) / slice.widthHz) * height
    }

    static func hz(y: CGFloat, slice: CwSkimSlice, height: CGFloat) -> Double {
        slice.highHz - Double(y / max(height, 1)) * slice.widthHz
    }

    /// A scroll step: `factor` under 1 zooms in.
    static func zoomed(widthHz: Double, by factor: Double) -> Double {
        min(max(widthHz * factor, minWidthHz), maxWidthHz)
    }

    /// The drag offset after the pointer moved `dragY` points (down is positive): the content
    /// follows the pointer, so dragging down brings higher frequencies into view.
    static func dragOffsetHz(from start: Double, dragY: CGFloat, widthHz: Double, height: CGFloat) -> Double {
        start + Double(dragY / max(height, 1)) * widthHz
    }

    /// Label centres for signals at `ideal` (sorted top to bottom), `rowHeight` apart at least and
    /// inside the panel.  Labels that would overlap form a cluster centred on its signals, so the
    /// leader lines fan out evenly; clusters that then touch merge.
    static func labelYs(ideal: [CGFloat], rowHeight h: CGFloat, height: CGFloat) -> [CGFloat] {
        guard !ideal.isEmpty else { return [] }
        let top = h / 2, bottom = max(top, height - h / 2)
        // Each cluster: first index, count, and its first label's y.
        var clusters: [(start: Int, count: Int, y: CGFloat)] = []
        func place(_ start: Int, _ count: Int) -> CGFloat {
            let mean = ideal[start..<start + count].reduce(0, +) / CGFloat(count)
            let first = mean - h * CGFloat(count - 1) / 2
            return min(max(first, top), bottom - h * CGFloat(count - 1))
        }
        for i in ideal.indices {
            clusters.append((i, 1, place(i, 1)))
            while clusters.count > 1 {
                let b = clusters[clusters.count - 1], a = clusters[clusters.count - 2]
                guard a.y + h * CGFloat(a.count) > b.y else { break }
                clusters.removeLast(2)
                clusters.append((a.start, a.count + b.count, place(a.start, a.count + b.count)))
            }
        }
        return clusters.flatMap { c in (0..<c.count).map { c.y + h * CGFloat($0) } }
    }

    static func opacity(nowMs: Int64, lastHeardMs: Int64) -> Double {
        let quiet = nowMs - lastHeardMs
        if quiet > goneAfterMs { return 0 }
        return quiet > dimAfterMs ? dimOpacity : 1
    }

    /// The rows the Live tab draws, top (highest frequency) first: inside the slice and not gone.
    /// When more than `capacity` fit the slice, the strongest stay.
    static func shownRows(_ rows: [CwSkimRow], slice: CwSkimSlice, nowMs: Int64, capacity: Int) -> [CwSkimRow] {
        var live = rows.filter {
            $0.freqHz >= slice.lowHz && $0.freqHz <= slice.highHz && opacity(nowMs: nowMs, lastHeardMs: $0.lastHeardMs) > 0
        }
        if live.count > max(capacity, 0) {
            live = Array(live.sorted { $0.snrDb > $1.snrDb }.prefix(max(capacity, 0)))
        }
        return live.sorted { $0.freqHz > $1.freqHz }
    }

    /// Splits a row's text so the spotted calls in it can be drawn in the Skim colour.
    static func textRuns(_ text: String, calls: Set<String>) -> [CwSkimTextRun] {
        var runs: [CwSkimTextRun] = []
        func add(_ s: Substring, _ isCall: Bool) {
            guard !s.isEmpty else { return }
            if let last = runs.last, last.isCall == isCall, !isCall {
                runs[runs.count - 1].text += s
            } else {
                runs.append(CwSkimTextRun(text: String(s), isCall: isCall))
            }
        }
        var rest = text[...]
        while let space = rest.firstIndex(of: " ") {
            let word = rest[..<space]
            add(word, calls.contains(String(word)))
            add(rest[space...space], false)
            rest = rest[rest.index(after: space)...]
        }
        add(rest, calls.contains(String(rest)))
        return runs
    }
}
