// LyraDSP Phase 0: the exchange timing every golden file depends on.
// Case rx_usb through the stock 2.11 dylib must give 384 fexchange0 calls,
// no error, 256 complex samples per call, two DSP blocks of exact zeros
// (calls 0-31) and the tone's arrival inside the third block (calls 32-47).
//   exit 0 pass, 1 fail, 2 environment problem.
//   argv[1]: the directory holding the pinned wdspWisdom01.
#include "chain_driver.h"
#include "chain_cases.h"

#include <bit>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <exception>
#include <string>
#include <string_view>

namespace {

int g_failures = 0;

void check(const char *name, bool ok)
{
    std::printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

constexpr std::size_t kCalls = 384;          // 24 DSP blocks x 16 calls at 192 kHz
constexpr std::size_t kOutComplex = 256;     // 1024 / (192000 / 48000), channel.c:49-52
constexpr std::size_t kZeroCalls = 32;       // two DSP blocks: iobuffs.c:409-416, main.c:46-47
constexpr std::size_t kToneBlockEnd = 48;    // calls 32-47: the first processed block

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 2) {
        std::fprintf(stderr, "usage: %s <wisdom-dir>\n", argv[0]);
        return 2;
    }
    std::string err;
    if (!lyradsp_test::setUpProcess(argv[1], &err)) {
        std::fprintf(stderr, "lyradsp_exchange_timing: %s\n", err.c_str());
        return 2;
    }

    const auto cases = lyradsp_test::chainCases();
    check("rx_usb is the first case in the list",
          !cases.empty() && std::string_view(cases.front().name) == "rx_usb");
    const lyradsp_test::ChainCase *c = lyradsp_test::findCase("rx_usb");
    check("findCase(\"rx_usb\") finds it", c != nullptr);
    if (!c) return 1;

    lyradsp_test::CaseOutput out;
    try {
        out = c->run();
    } catch (const std::exception &e) {
        std::fprintf(stderr, "lyradsp_exchange_timing: rx_usb: %s\n", e.what());
        return 1;
    }

    std::printf("  observed: %zu calls, %zu output doubles\n",
                out.errors.size(), out.out.size());
    check("384 calls recorded",
          out.errors.size() == kCalls && out.outComplex.size() == kCalls);

    bool errorsZero = !out.errors.empty();
    for (int32_t e : out.errors) errorsZero = errorsZero && e == 0;
    check("every error is 0", errorsZero);

    bool all256 = !out.outComplex.empty();
    for (uint32_t n : out.outComplex) all256 = all256 && n == kOutComplex;
    check("every outComplex is 256", all256);

    const bool sized = out.out.size() == 2 * kCalls * kOutComplex;
    check("output holds 384 x 256 complex samples", sized);
    if (!sized || out.errors.size() != kCalls) return 1;

    const std::size_t perCall = 2 * kOutComplex;
    // Bit patterns, not ==: this thread runs with FPCR.FZ set (OpenChannel set
    // it), under which a compare flushes a denormal to zero, and -0.0 == 0.0.
    bool zeros = true;
    for (std::size_t i = 0; i < kZeroCalls * perCall; ++i)
        zeros = zeros && std::bit_cast<uint64_t>(out.out[i]) == 0;
    check("calls 0-31 are exactly 0.0 in every sample", zeros);

    double peak = 0.0;
    std::size_t firstLoudCall = kToneBlockEnd;
    for (std::size_t call = kZeroCalls; call < kToneBlockEnd; ++call) {
        for (std::size_t i = 0; i < perCall; ++i) {
            const double a = std::fabs(out.out[call * perCall + i]);
            if (a > peak) peak = a;
            if (a > 1e-3 && firstLoudCall == kToneBlockEnd) firstLoudCall = call;
        }
    }
    std::printf("  observed: peak |sample| over calls 32-47 = %.6g; first call above 1e-3: %zu\n",
                peak, firstLoudCall);
    check("largest |sample| over calls 32-47 exceeds 1e-3", peak > 1e-3);

    return g_failures ? 1 : 0;
}
