// LyraDSP Phase 0: the driver notices FFTW wisdom the pinned file lacks.
// After setUpProcess, measuring a plan for a size no case uses (4099) must
// make wisdomGrew report new lines; this is how --golden refuses a run whose
// plans the pinned wisdom does not fix.
//   exit 0 pass, 1 fail, 2 environment problem.
//   argv[1]: the directory holding the pinned wdspWisdom01.
#include "chain_driver.h"

#include <fftw3.h>

#include <cstdio>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

void check(const char *name, bool ok)
{
    std::printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 2) {
        std::fprintf(stderr, "usage: %s <wisdom-dir>\n", argv[0]);
        return 2;
    }
    std::string err;
    if (!lyradsp_test::setUpProcess(argv[1], &err)) {
        std::fprintf(stderr, "lyradsp_driver_detects_wisdom_growth: %s\n", err.c_str());
        return 2;
    }

    std::vector<std::string> lines;
    check("no growth reported straight after setUpProcess",
          !lyradsp_test::wisdomGrew(&lines) && lines.empty());

    constexpr int kSize = 4099;
    fftw_complex *in = fftw_alloc_complex(kSize);
    fftw_complex *out = fftw_alloc_complex(kSize);
    if (!in || !out) return 2;
    fftw_plan plan = fftw_plan_dft_1d(kSize, in, out, FFTW_FORWARD, FFTW_MEASURE);
    check("fftw_plan_dft_1d(4099, FFTW_FORWARD, FFTW_MEASURE) plans", plan != nullptr);

    lines.clear();
    const bool grew = lyradsp_test::wisdomGrew(&lines);
    std::printf("  observed: %zu new wisdom line(s)\n", lines.size());
    check("wisdomGrew(&lines) is true", grew);
    check("lines is non-empty", !lines.empty());

    if (plan) fftw_destroy_plan(plan);
    fftw_free(out);
    fftw_free(in);
    return g_failures ? 1 : 0;
}
