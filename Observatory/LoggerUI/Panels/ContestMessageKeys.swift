import SwiftUI

/// The F1 to F6 messages of the contest entry card, and Stop where there is a keyer to stop.
struct ContestMessageKeys: View {
    let model: ContestEntryModel

    var body: some View {
        let keyer = model.keyer, refusal = model.refusal
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                ForEach(model.messages) { m in
                    let gap = keyer == nil ? nil : model.gap(in: m)
                    Button("F\(m.key)  \(m.label)") { model.send(key: m.key) }
                        .buttonStyle(.loggerPlain)
                        .help(gap ?? model.text(of: m))
                        .disabled(keyer == nil || refusal != nil || gap != nil)
                }
                if let keyer {
                    Button("Stop") { model.stopSending() }
                        .buttonStyle(keyer.isSending ? .loggerBold(LoggerStyle.red) : .loggerPlain)
                        // Only while sending, so that Escape goes on clearing the entry.
                        .keyboardShortcut(keyer.isSending ? KeyboardShortcut(.escape, modifiers: []) : nil)
                        .help("Stop sending now (Escape)")
                }
            }
            if keyer == nil {
                LoggerNote("No keyer is connected, so the message keys send nothing.")
            } else if let why = refusal ?? model.sendProblem, why != model.radioWarning {
                // The card has already said that the band is not the contest's.
                LoggerNote(why, kind: .warning)
            }
        }
    }
}
