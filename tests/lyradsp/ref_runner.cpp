// LyraDSP reference runner: records what the WDSP this executable links
// produces for every chain case.
//   lyradsp_ref_runner --list
//   lyradsp_ref_runner --make-wisdom <dir>
//   lyradsp_ref_runner --golden <wisdom-dir> <out-dir> [case ...]
// exit 0 ok, 1 failure, 2 environment problem (or a bad command line).
#include "chain_driver.h"
#include "chain_cases.h"
#include "golden_io.h"

#include "wdsp.h"

#include <fftw3.h>

#include <cstdio>
#include <exception>
#include <filesystem>
#include <string>
#include <string_view>
#include <system_error>
#include <vector>

namespace fs = std::filesystem;
using namespace lyradsp_test;

namespace {

int usage()
{
    std::fprintf(stderr,
                 "usage: lyradsp_ref_runner --list\n"
                 "       lyradsp_ref_runner --make-wisdom <dir>\n"
                 "       lyradsp_ref_runner --golden <wisdom-dir> <out-dir> [case ...]\n");
    return 2;
}

int list()
{
    for (const ChainCase &c : chainCases())
        std::printf("%s\t%s\n", c.name, caseKindName(c.kind));
    return 0;
}

// Imports <dir>/wdspWisdom01 if it imports, otherwise builds it through
// WDSPwisdom (minutes); runs every case once so FFTW plans everything the
// cases plan; writes the merged wisdom back.
int makeWisdom(const fs::path &dir)
{
    const std::vector<std::string> overrides = overrideFilesInCwd();
    if (!overrides.empty()) {
        for (const std::string &name : overrides)
            std::fprintf(stderr, "lyradsp_ref_runner: the working directory holds %s\n",
                         name.c_str());
        return 2;
    }
    clearNnrModelPaths();

    std::string dirArg = wisdomDirArg(dir);
    if (dirArg.empty()) return usage();
    std::error_code ec;
    fs::create_directories(dirArg, ec);
    if (ec) {
        std::fprintf(stderr, "lyradsp_ref_runner: cannot create %s: %s\n", dirArg.c_str(),
                     ec.message().c_str());
        return 2;
    }
    const std::string file = dirArg + "wdspWisdom01";

    const int rc = WDSPwisdom(dirArg.data());
    if (rc == 0) {
        std::printf("imported %s\n", file.c_str());
    } else if (rc == 1) {
        std::printf("built %s through WDSPwisdom\n", file.c_str());
    } else {
        std::fprintf(stderr, "lyradsp_ref_runner: WDSPwisdom(\"%s\") returned %d\n",
                     dirArg.c_str(), rc);
        return 2;
    }

    for (const ChainCase &c : chainCases()) {
        try {
            const CaseOutput out = c.run();
            std::printf("ran %s: %zu calls\n", c.name, out.errors.size());
        } catch (const std::exception &e) {
            std::fprintf(stderr, "lyradsp_ref_runner: %s: %s\n", c.name, e.what());
            return 1;
        }
    }

    if (fftw_export_wisdom_to_filename(file.c_str()) != 1) {
        std::fprintf(stderr, "lyradsp_ref_runner: cannot write %s\n", file.c_str());
        return 2;
    }
    std::printf("wrote %s (%s)\n", file.c_str(), fftw_version);
    return 0;
}

int golden(const fs::path &wisdomDir, const fs::path &outDir,
           const std::vector<std::string_view> &names)
{
    // With no names, every case runs, in list order.  Smoke cases run without
    // a file but still take part in the final wisdomGrew check.  Naming cases
    // selects them; it never reorders.
    std::vector<const ChainCase *> selected;
    for (std::string_view name : names) {
        if (!findCase(name)) {
            std::fprintf(stderr, "lyradsp_ref_runner: no case named %.*s (see --list)\n",
                         static_cast<int>(name.size()), name.data());
            return 2;
        }
    }
    for (const ChainCase &c : chainCases()) {
        bool want = names.empty();
        for (std::string_view name : names) want = want || name == c.name;
        if (want) selected.push_back(&c);
    }

    std::string err;
    if (!setUpProcess(wisdomDir, &err)) {
        std::fprintf(stderr, "lyradsp_ref_runner: %s\n", err.c_str());
        return 2;
    }
    std::error_code ec;
    fs::create_directories(outDir, ec);
    if (ec) {
        std::fprintf(stderr, "lyradsp_ref_runner: cannot create %s: %s\n",
                     outDir.string().c_str(), ec.message().c_str());
        return 2;
    }

    for (const ChainCase *c : selected) {
        CaseOutput out;
        try {
            out = c->run();
        } catch (const std::exception &e) {
            std::fprintf(stderr, "lyradsp_ref_runner: %s: %s\n", c->name, e.what());
            return 1;
        }
        if (c->kind == CaseKind::Smoke) {
            std::printf("%s: %zu calls (smoke, not recorded)\n", c->name, out.errors.size());
            continue;
        }
        const fs::path file = outDir / (std::string(c->name) + ".golden");
        if (!writeGolden(file, out, &err)) {
            std::fprintf(stderr, "lyradsp_ref_runner: %s\n", err.c_str());
            return 2;
        }
        std::printf("%s: %zu calls -> %s\n", c->name, out.errors.size(), file.string().c_str());
    }

    std::vector<std::string> grown;
    if (wisdomGrew(&grown)) {
        std::fprintf(stderr,
                     "lyradsp_ref_runner: FFTW planned %zu wisdom line(s) the pinned wisdom "
                     "does not hold, so these goldens may not reproduce:\n",
                     grown.size());
        for (const std::string &line : grown) std::fprintf(stderr, "  %s\n", line.c_str());
        std::fprintf(stderr, "rerun lyradsp_ref_runner --make-wisdom %s\n",
                     wisdomDirArg(wisdomDir).c_str());
        return 1;
    }
    return 0;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc < 2) return usage();
    const std::string_view mode = argv[1];
    if (mode == "--list" && argc == 2) return list();
    if (mode == "--make-wisdom" && argc == 3) return makeWisdom(argv[2]);
    if (mode == "--golden" && argc >= 4) {
        std::vector<std::string_view> names;
        for (int i = 4; i < argc; ++i) names.emplace_back(argv[i]);
        return golden(argv[2], argv[3], names);
    }
    return usage();
}
