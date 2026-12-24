import SwiftUI

/// Settings → CW, natively (SettingsDialog::buildCwTab): the keyer, break-in and the radio's
/// sidetone. None of these key the radio; they set how a paddle, the KEY jack or CW text keys it.
///
/// Left out on the Mac: the classic tab's "CW key over COM port" group (a serial key line), with
/// the CAT / Serial page. A paddle or external keyer goes to the HL2 KEY jack.
struct CwSettingsPane: View {
    @Bindable var store: SettingsStore

    /// HL2Stream's break-in modes (0 QSK, 1 Semi, 2 Manual).
    nonisolated static let breakInOptions: [(value: Int, title: String)] = [
        (0, "QSK (full break-in)"), (1, "Semi break-in"), (2, "Manual (hold PTT)"),
    ]

    /// The hang time applies to QSK and Semi; in Manual the PTT holds TX.
    nonisolated static func hangApplies(breakIn: Int) -> Bool { breakIn != 2 }

    var body: some View {
        let iambic = store.pageBool("cw.iambic", true)
        let sidetone = store.pageBool("cw.sidetoneOn", true)
        let breakIn = store.pageInt("cw.breakIn", 0)
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("Keyer", subtitle: "Paddle, KEY jack and CW text") {
                SettingsRow("Speed", help: "Keyer speed in words per minute (PARIS), for the radio's paddle keyer and for CW text. Same as the console's WPM. Default 25.") {
                    SettingsNumberField("Keyer speed", value: store.pageInt("cw.speedWpm", 25), range: 1...60,
                                        suffix: "WPM")
                }
                SettingsRow("Pitch", help: "The one CW pitch, shared by receive and transmit: the RX beat note, the carrier marker, the TX offset and the sidetone. Same as the console's Pitch. Default 600 Hz.") {
                    SettingsNumberField("CW pitch", value: store.pageInt("cw.pitchHz", 600), range: 200...1500,
                                        step: 10, suffix: "Hz")
                }
                SettingsRow("Weight", help: "Mark-to-space ratio of dots and dashes. 50 % is standard; higher sends heavier, longer marks.") {
                    SettingsNumberField("Keyer weight", value: store.pageInt("cw.weight", 50), range: 33...66,
                                        suffix: "%")
                }
                SettingsCheck("Iambic keyer (off for a straight key)", isOn: iambic)
                    .help("On for a dual-lever paddle. Off for a straight key, a bug or an external keyer, whose timing then passes straight through.")
                SettingsRow("Iambic mode", help: "Mode B adds the opposite element after you release both paddles (the common choice). Mode A doesn't.") {
                    SettingsMenuPicker("Iambic mode", selection: store.pageBool("cw.modeB", false),
                                       options: [(false, "Iambic A"), (true, "Iambic B")])
                }
                .disabled(!iambic.wrappedValue)
                SettingsCheck("Reverse paddles (dot and dash swapped)", isOn: store.pageBool("cw.reversePaddles", false))
                SettingsCheck("Strict character spacing", isOn: store.pageBool("cw.strictSpacing", false))
                    .help("Keep exact spacing between elements even when you send faster than the set speed.")
            }
            SettingsCard("Break-in") {
                SettingsRow("Mode", help: "QSK: full break-in, the radio keys itself and receive stays live between elements. Semi: transmits while you key, back to receive after the hang time. Manual: hold PTT (a foot switch) and key within it.") {
                    SettingsMenuPicker("Break-in mode", selection: breakIn, options: Self.breakInOptions)
                }
                SettingsRow("Hang time", help: "How long the radio stays keyed after the last element before it drops back to receive. QSK and Semi only. Default 300 ms.") {
                    SettingsNumberField("Break-in hang time", value: store.pageInt("cw.hangMs", 300), range: 0...1000,
                                        step: 10, suffix: "ms")
                }
                .disabled(!Self.hangApplies(breakIn: breakIn.wrappedValue))
            }
            SettingsCard("Sidetone", subtitle: "Made in the radio, on its phones jack") {
                SettingsCheck("Radio sidetone", isOn: sidetone)
                    .help("The HL2 makes the sidetone itself, at the CW pitch, so there's no delay from the Mac's audio path.")
                SettingsRow("Level", help: "Sidetone level, 0 to 127.") {
                    SettingsNumberField("Sidetone level", value: store.pageInt("cw.sidetoneLevel", 64), range: 0...127)
                }
                .disabled(!sidetone.wrappedValue)
            }
            SettingsCard("External keyer") {
                SettingsNote("Connect a Winkeyer or other keyer's KEY output to the HL2's KEY jack and turn Iambic keyer off, so the keyer's own timing passes straight through. Its USB port is for its own setup app or your logger, not Lyra.")
            }
        }
    }
}

#Preview("CW") {
    CwSettingsPane(store: SettingsStore(backend: MockSettingsBackend()))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
