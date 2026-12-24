import SwiftUI

/// The transmit out-of-band banner: big, centred at the top of the Main spectrum and pulsing,
/// so it can't be missed. It follows the engine's advisory live, so it appears as the dial or
/// filter walks the signal past an edge while keyed and clears when the signal is back in band
/// or on unkey. Advisory only: nothing here inhibits transmit. Display-only (no hit testing),
/// so the spectrum underneath keeps every gesture. The Qt panadapter's banner, ported.
struct TxBandWarningBanner: View {
    let warning: TxBandWarning
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let fill = Color(hex: "#300000").opacity(0.88)
    nonisolated static let stroke = Color(hex: "#FF4136")
    nonisolated static let text = Color(hex: "#FFE0E0")

    /// What VoiceOver reads.
    nonisolated static func spokenText(_ w: TxBandWarning) -> String {
        "Transmit warning: \(w.title.capitalized). \(w.detail)"
    }

    private var card: some View {
        VStack(spacing: 2) {
            Text("\u{26A0}  \(warning.title)")
                .font(.system(size: 15, weight: .bold))
            Text(warning.detail)
                .font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(Self.text)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.fill))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Self.stroke, lineWidth: 2))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenText(warning))
    }

    var body: some View {
        if reduceMotion {
            card
        } else {
            card.phaseAnimator([1.0, 0.5]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.48) }
        }
    }
}
