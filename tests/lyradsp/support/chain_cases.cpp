// LyraDSP tests: the chain cases.  Phase 0 holds rx_usb alone.
#include "chain_cases.h"

#include "chain_driver.h"
#include "signal.h"

#include <cmath>

namespace lyradsp_test {

namespace {

// rx_usb: Lyra's default receiver (USB, 100-2400 Hz) on a +1 kHz tone at
// -20 dBFS over complex Gaussian noise at -100 dBFS, 192 kHz input.
CaseOutput runRxUsb()
{
    constexpr double kRate = kRxDefaultInRate;
    ComplexTone tone(1000.0, kRate, dbfsToAmplitude(-20.0));
    GaussianNoise noise(0x52585F555342ull);   // "RX_USB"
    const double sigma = dbfsToAmplitude(-100.0) / std::sqrt(2.0);

    RxCaseSpec spec;
    spec.inRate = kRxDefaultInRate;
    spec.fill = [&](double *iq, int frames) {
        for (int n = 0; n < frames; ++n) {
            double i, q;
            tone.next(&i, &q);
            iq[2 * n + 0] = i + sigma * noise.next();
            iq[2 * n + 1] = q + sigma * noise.next();
        }
    };
    // No setters of its own: Lyra's defaults already select USB 100-2400 Hz.
    return runRxCase(spec);
}

constexpr ChainCase kCases[] = {
    {"rx_usb", CaseKind::Rx, &runRxUsb},
};

}  // namespace

std::span<const ChainCase> chainCases() { return kCases; }

const ChainCase *findCase(std::string_view name)
{
    for (const ChainCase &c : kCases)
        if (name == c.name) return &c;
    return nullptr;
}

const char *caseKindName(CaseKind kind)
{
    switch (kind) {
    case CaseKind::Rx: return "rx";
    case CaseKind::Tx: return "tx";
    case CaseKind::External: return "external";
    case CaseKind::Smoke: return "smoke";
    }
    return "?";
}

}  // namespace lyradsp_test
