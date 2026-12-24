#if LYRA_BRIDGE
// Compiled only in the CMake build, where the bridging header exposes LyraEngineFacade.
// The Panels category (src/bridge/LyraEngineFacadePanels.mm) reaches the engine models the
// native tool panels edit; this file only translates between it and the Swift types.
import Foundation

extension LyraEngineFacade: EqBackend {
    private static func side(_ s: EqSide) -> LyraEqSide { s == .rx ? .rx : .tx }

    func eqState(_ side: EqSide) -> EqState? {
        guard let r = eqReading(for: Self.side(side)) else { return nil }
        let n = r.numBands
        let bands = (0..<n).map { i in
            EqBand(enabled: r.bandEnabled[i].boolValue,
                   type: EqFilterType(rawValue: r.bandType[i].intValue) ?? .peak,
                   freqHz: r.bandFreqHz[i].doubleValue, gainDb: r.bandGainDb[i].doubleValue,
                   q: r.bandQ[i].doubleValue)
        }
        return EqState(bypass: r.bypass, makeupDb: r.makeupDb, selectedBand: r.selectedBand,
                       bands: bands, analyzer: EqAnalyzerMode(rawValue: r.analyzerMode) ?? .spectrum,
                       accumulate: r.accumulate, beforeAfter: r.beforeAfter,
                       peakDecay: EqPeakDecay(rawValue: r.peakDecayMode) ?? .medium,
                       nyquistHz: r.spectrumNyquistHz, bandwidthHz: r.bandwidthHz, mode: r.mode)
    }

    func eqResponse(_ side: EqSide, at hz: [Double]) -> [Double] {
        eqResponse(for: Self.side(side), atFrequencies: hz.map { NSNumber(value: $0) })
            .map(\.doubleValue)
    }

    func eqSpectrum(_ side: EqSide, beforeEq: Bool) -> [Float] {
        let data = eqSpectrum(for: Self.side(side), beforeEq: beforeEq)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    func applyEq(_ edit: EqEdit, side s: EqSide) {
        let side = Self.side(s)
        switch edit {
        case .bypass(let on): setEqBypass(on, side: side)
        case .makeup(let db): setEqMakeupDb(db, side: side)
        case .select(let i): setEqSelectedBand(i, side: side)
        case .enabled(let i, let on): setEqBand(i, enabled: on, side: side)
        case .type(let i, let t): setEqBand(i, type: t.rawValue, side: side)
        case .freq(let i, let hz): setEqBand(i, freqHz: hz, side: side)
        case .gain(let i, let db): setEqBand(i, gainDb: db, side: side)
        case .q(let i, let q): setEqBand(i, q: q, side: side)
        case .resetBand(let i): resetEqBand(i, side: side)
        case .resetAll: resetEqAllBands(for: side)
        case .analyzer(let m): setEqAnalyzerMode(m.rawValue, side: side)
        case .accumulate(let on): setEqAccumulate(on, side: side)
        case .beforeAfter(let on): setEqBeforeAfter(on, side: side)
        case .peakDecay(let d): setEqPeakDecayMode(d.rawValue, side: side)
        }
    }
}

extension LyraEngineFacade: PanelObjectBackend {
    func panelValue(_ object: String, _ property: String) -> SettingValue? {
        Self.settingValue(from: panelValue(forObject: object, property: property))
    }

    @discardableResult func setPanelValue(_ value: SettingValue, _ object: String, _ property: String) -> Bool {
        setPanelValue(Self.boxed(value), object: object, property: property)
    }

    @discardableResult func invokePanel(_ object: String, _ method: String, _ args: [SettingValue]) -> SettingValue? {
        Self.settingValue(from: invokePanelObject(object, method: method, arguments: args.map(Self.boxed)))
    }
}

extension LyraEngineFacade: CwSkimBackend {
    func cwSkimState() -> CwSkimState? {
        guard let r = cwSkimReading() else { return nil }
        return CwSkimState(
            enabled: r.enabled, status: r.status,
            rows: r.rows.map {
                CwSkimRow(id: $0.rowId, freqHz: $0.freqHz, snrDb: $0.snrDb, wpm: $0.wpm, text: $0.text,
                          firstSeenMs: $0.firstSeenMs, lastHeardMs: $0.lastHeardMs)
            },
            spots: r.spots.map {
                CwSkimSpot(call: $0.call, freqHz: $0.freqHz, snrDb: $0.snrDb, wpm: $0.wpm,
                           lastHeardMs: $0.lastHeardMs)
            },
            vfoHz: r.vfoHz, spanLowHz: r.spanLowHz, spanHighHz: r.spanHighHz, skimColor: r.skimColor,
            spectrumRowsPerSecond: r.spectrumRowsPerSecond)
    }

    func cwSkimColumns(after serial: Int64) -> [CwSkimColumn] {
        readCwSkimColumns(after: serial).map {
            CwSkimColumn(serial: $0.serial, lowHz: $0.lowHz, binHz: $0.binHz,
                         db: $0.db.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        }
    }

    // setCwSkimColumnsPerSecond(_:), setCwSkimEnabled(_:) and cwSkimColumnSerial
    // are the Panels category's own.

    func tuneCwSkim(hz: Double) { tuneCwSkimHz(hz) }

    func activateCwSkimSpot(call: String) { activateCwSkimSpot(call as String) }
}

extension LyraEngineFacade: QrvBackend {
    func qrvState() -> QrvState? {
        guard let r = qrvReading() else { return nil }
        let rows = r.rows.map {
            QrvRow(call: $0.call, band: $0.band, mode: $0.mode, hz: $0.hz >= 0 ? $0.hz : nil,
                   app: $0.app, note: $0.note, spottable: $0.spottable)
        }
        return QrvState(optIn: r.optIn, publishing: r.publishing, callsign: r.callsign,
                        lastError: r.lastError, rows: rows)
    }

    // setQrvPublishing(_:) and setQrvRosterWatching(_:) are the Panels category's own methods.

    func tuneQrvSpot(hz: Int64, mode: String) { tuneQrvSpotHz(hz, mode: mode) }
}
#endif
