import Foundation

/// One transverter the operator set up and switched on (`XvtrSlots`), in the frequencies heard on the air.
struct Transverter: Equatable, Sendable, Identifiable {
    var slot: Int
    var name: String
    var lowHz: Int64
    var highHz: Int64
    var receiveOnly: Bool
    var paOff: Bool

    var id: Int { slot }

    /// A row of the bridge's "xvtr.bands"; nil when something is missing.
    nonisolated init?(_ v: SettingValue) {
        guard let slot = v["index"]?.intValue, let name = v["name"]?.stringValue, let low = v["low"]?.doubleValue, let high = v["high"]?.doubleValue,
              low.isFinite, high.isFinite, 0 < low, low < high, high <= Double(UInt32.max) else { return nil }
        self.init(slot: slot, name: name, lowHz: Int64(low), highHz: Int64(high),
                  receiveOnly: v["rxOnly"]?.boolValue ?? true, paOff: v["disablePa"]?.boolValue ?? true)
    }

    nonisolated init(slot: Int, name: String, lowHz: Int64, highHz: Int64, receiveOnly: Bool = false, paOff: Bool = true) {
        (self.slot, self.name, self.lowHz, self.highHz, self.receiveOnly, self.paOff) = (slot, name, lowHz, highHz, receiveOnly, paOff)
    }
}

/// A transverter as the operator types it, and what is wrong with it. Frequencies are in MHz.
struct TransverterDraft: Equatable, Sendable, Identifiable {
    nonisolated static let slots = 0..<8
    nonisolated static let nameLimit = 12
    /// The Hermes-Lite 2 samples at 76.8 MHz, so it hears nothing above half of that.
    nonisolated static let radioHighMHz = 38.4
    nonisolated static let radioLowMHz = 0.1
    /// The dial is a 32-bit number of hertz.
    nonisolated static let dialHighMHz = 4294.0
    nonisolated static let errorLimitHz = 1e6
    /// Beyond any figure that means something, on or off.
    nonisolated static let figureLimitHz = 1e13

    var index: Int
    var name = ""
    var enabled = false
    var lowMHz = 0.0
    var highMHz = 0.0
    var loMHz = 0.0
    var errorHz = 0.0
    /// The engine starts a slot with the radio's own amplifier off, and receive-only off.
    var paOff = true
    var receiveOnly = false
    /// Saved here at least once. The engine comes with three example slots, already on; those are not anyone's transverter.
    var isSetUp = false

    var id: Int { index }

    nonisolated init(index: Int) { self.index = index }

    /// A row of the bridge's "xvtr.slots".
    nonisolated init?(_ v: SettingValue) {
        guard let i = v["index"]?.intValue, Self.slots.contains(i) else { return nil }
        index = i
        name = v["name"]?.stringValue ?? ""
        enabled = v["enabled"]?.boolValue ?? false
        lowMHz = (v["low"]?.doubleValue ?? 0) / 1e6
        highMHz = (v["high"]?.doubleValue ?? 0) / 1e6
        loMHz = (v["lo"]?.doubleValue ?? 0) / 1e6
        errorHz = v["error"]?.doubleValue ?? 0
        paOff = v["disablePa"]?.boolValue ?? true
        receiveOnly = v["rxOnly"]?.boolValue ?? false
        isSetUp = v["setUp"]?.boolValue ?? false
    }

    /// What "xvtr.set" takes.
    var saved: SettingValue {
        .map(["index": .int(index), "name": .string(trimmed), "enabled": .bool(enabled),
              "low": .double((lowMHz * 1e6).rounded()), "high": .double((highMHz * 1e6).rounded()), "lo": .double((loMHz * 1e6).rounded()),
              "error": .double(errorHz.rounded()), "disablePa": .bool(paOff), "rxOnly": .bool(receiveOnly)])
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Where the radio itself is tuned across the band.
    var radioMHz: (low: Double, high: Double) {
        // To the hertz, as it is saved.
        func side(_ mhz: Double) -> Double { ((mhz - loMHz) * 1e6 - errorHz).rounded() / 1e6 }
        return (side(lowMHz), side(highMHz))
    }

    /// The first thing wrong, in the order the fields are in; nil when it can be saved. `others` are the slots that are on.
    func problem(others: [TransverterDraft]) -> String? {
        if trimmed.isEmpty { return "Give it a name for its button." }
        // As the engine counts and cuts it.
        if trimmed.utf16.count > Self.nameLimit {
            return "The name can have \(Self.nameLimit) characters at most" + (trimmed.count > Self.nameLimit ? "." : ", and an emoji counts as two or more.")
        }
        let hz = [lowMHz * 1e6, highMHz * 1e6, loMHz * 1e6, errorHz]
        guard hz.allSatisfy(\.isFinite) else { return "One of the frequencies is not a number." }
        if hz.contains(where: { abs($0) > Self.figureLimitHz }) { return "One of the frequencies can\u{2019}t be used." }
        // Off, it does nothing, so half a set of figures can be put by.
        guard enabled else { return nil }
        if lowMHz >= highMHz { return "The band has to end above where it starts." }
        if lowMHz < Self.radioHighMHz { return "The radio tunes below \(Self.radioHighMHz) MHz by itself, so the band has to start above that." }
        if highMHz > Self.dialHighMHz { return "Lyra\u{2019}s dial stops at \(Int(Self.dialHighMHz)) MHz." }
        if abs(errorHz.rounded()) > Self.errorLimitHz { return "The oscillator error can be 1 MHz at most." }
        if (loMHz * 1e6).rounded() < 0 { return "The oscillator can\u{2019}t be below zero." }
        let radio = radioMHz
        if radio.low < Self.radioLowMHz { return "The transverter\u{2019}s oscillator has to be below the band it is for." }
        if radio.high > Self.radioHighMHz {
            return String(format: "The radio would have to tune to %.3f MHz, and it stops at %.1f. Check the oscillator, or make the band narrower.", radio.high, Self.radioHighMHz)
        }
        if let o = others.first(where: { $0.index != index && $0.enabled && $0.lowMHz <= highMHz && lowMHz <= $0.highMHz }) {
            return o.isSetUp ? "It overlaps slot \(o.index + 1), \(o.name). Switch that one off or change the band."
                : "It overlaps slot \(o.index + 1), \(o.name), an example that came with Lyra. Put your transverter in that slot instead."
        }
        return nil
    }

    /// What saving would let the radio transmit that it could not before; nil when it adds nothing. A slot that sends
    /// already, moved to another band or put behind another oscillator, is another transverter.
    func risk(was old: TransverterDraft?) -> String? {
        func sends(_ d: TransverterDraft?) -> Bool { d.map { $0.enabled && !$0.receiveOnly } ?? false }
        // To the hertz, as they are saved.
        func place(_ d: TransverterDraft) -> [Double] { [d.lowMHz, d.highMHz, d.loMHz].map { ($0 * 1e6).rounded() } }
        let before = old?.isSetUp == true ? old : nil
        guard sends(self) else { return nil }
        let moved = before.map { place($0) != place(self) } ?? false
        if !paOff, moved || !(sends(before) && before?.paOff == false) {
            return "Lyra could then send the radio\u{2019}s full power, up to 5 watts, into this transverter. Most take a small fraction of a watt and are destroyed by more."
        }
        if !sends(before) {
            return "Lyra could then transmit into this transverter. The radio\u{2019}s amplifier stays off, but it still sends its low-level drive. If the transverter only receives, choose Receive only."
        }
        if moved {
            return String(format: "Lyra could then transmit somewhere new: %.3f to %.3f MHz, with the radio itself on %.3f to %.3f MHz. Check that the transverter is made for that.",
                          lowMHz, highMHz, radioMHz.low, radioMHz.high)
        }
        return nil
    }
}
