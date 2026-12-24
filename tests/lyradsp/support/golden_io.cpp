// LyraDSP tests: golden files and their comparison.  See golden_io.h.
#include "golden_io.h"

#include <algorithm>
#include <bit>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iterator>
#include <limits>
#include <system_error>
#include <vector>

namespace lyradsp_test {

static_assert(std::endian::native == std::endian::little,
              "golden files are little-endian and written from memory as-is");

namespace {

constexpr char kMagic[8] = {'L', 'Y', 'R', 'A', 'G', 'L', 'D', '1'};
constexpr uint32_t kVersion = 1;
constexpr std::size_t kHeaderBytes = sizeof kMagic + sizeof(uint32_t) + sizeof(uint64_t);

// errors and outComplex agree on the call count, and out holds exactly the
// samples outComplex says.
bool wellFormed(const CaseOutput &o)
{
    if (o.errors.size() != o.outComplex.size()) return false;
    uint64_t complexTotal = 0;
    for (uint32_t n : o.outComplex) complexTotal += n;
    return o.out.size() == 2 * complexTotal;
}

template <typename T>
void put(std::ofstream &f, const T *data, std::size_t count)
{
    f.write(reinterpret_cast<const char *>(data),
            static_cast<std::streamsize>(count * sizeof(T)));
}

}  // namespace

bool writeGolden(const std::filesystem::path &path, const CaseOutput &out, std::string *err)
{
    if (!wellFormed(out)) {
        *err = "malformed case output: call and sample counts disagree";
        return false;
    }
    std::ofstream f(path, std::ios::binary | std::ios::trunc);
    if (!f) {
        *err = "cannot open " + path.string() + " for writing";
        return false;
    }
    const uint64_t calls = out.errors.size();
    f.write(kMagic, sizeof kMagic);
    put(f, &kVersion, 1);
    put(f, &calls, 1);
    put(f, out.errors.data(), out.errors.size());
    put(f, out.outComplex.data(), out.outComplex.size());
    put(f, out.out.data(), out.out.size());
    f.close();
    if (!f) {
        *err = "cannot write " + path.string();
        return false;
    }
    return true;
}

bool readGolden(const std::filesystem::path &path, CaseOutput *out, std::string *err)
{
    std::ifstream f(path, std::ios::binary);
    if (!f) {
        *err = "cannot open " + path.string();
        return false;
    }
    std::vector<char> bytes((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    if (f.bad()) {
        *err = "cannot read " + path.string();
        return false;
    }
    if (bytes.size() < kHeaderBytes || std::memcmp(bytes.data(), kMagic, sizeof kMagic) != 0) {
        *err = path.string() + " is not a golden file (no LYRAGLD1 header)";
        return false;
    }
    uint32_t version;
    uint64_t calls;
    std::memcpy(&version, bytes.data() + sizeof kMagic, sizeof version);
    std::memcpy(&calls, bytes.data() + sizeof kMagic + sizeof version, sizeof calls);
    if (version != kVersion) {
        *err = path.string() + " has format version " + std::to_string(version) +
               ", expected " + std::to_string(kVersion);
        return false;
    }
    const std::size_t rest = bytes.size() - kHeaderBytes;
    const std::size_t perCall = sizeof(int32_t) + sizeof(uint32_t);
    if (calls > rest / perCall) {
        *err = path.string() + " is truncated: " + std::to_string(calls) + " calls declared";
        return false;
    }
    const std::size_t n = static_cast<std::size_t>(calls);
    const char *p = bytes.data() + kHeaderBytes;

    CaseOutput o;
    o.errors.resize(n);
    o.outComplex.resize(n);
    std::memcpy(o.errors.data(), p, n * sizeof(int32_t));
    p += n * sizeof(int32_t);
    std::memcpy(o.outComplex.data(), p, n * sizeof(uint32_t));
    p += n * sizeof(uint32_t);

    uint64_t complexTotal = 0;
    for (uint32_t c : o.outComplex) complexTotal += c;
    const std::size_t sampleBytes = rest - n * perCall;
    if (complexTotal > sampleBytes / (2 * sizeof(double)) ||
        sampleBytes != complexTotal * 2 * sizeof(double)) {
        *err = path.string() + " holds " + std::to_string(sampleBytes) +
               " sample bytes; its counts declare " + std::to_string(complexTotal) +
               " complex samples";
        return false;
    }
    o.out.resize(static_cast<std::size_t>(complexTotal * 2));
    std::memcpy(o.out.data(), p, sampleBytes);
    *out = std::move(o);
    return true;
}

OutputDiff compareOutputs(const CaseOutput &ref, const CaseOutput &got)
{
    OutputDiff d{true, 0, 0, 0.0};
    if (!wellFormed(ref) || !wellFormed(got)) {
        d = {false, 0, 0, std::numeric_limits<double>::infinity()};
        return d;
    }
    auto mark = [&d](std::size_t call, std::size_t sample) {
        if (!d.identical) return;
        d.identical = false;
        d.firstCall = call;
        d.firstSample = sample;
    };

    const std::size_t calls = std::min(ref.errors.size(), got.errors.size());
    std::size_t offRef = 0, offGot = 0;   // in doubles
    for (std::size_t c = 0; c < calls; ++c) {
        const std::size_t nRef = ref.outComplex[c], nGot = got.outComplex[c];
        if (ref.errors[c] != got.errors[c] || nRef != nGot) mark(c, 0);
        const std::size_t common = std::min(nRef, nGot);
        for (std::size_t s = 0; s < common; ++s) {
            for (std::size_t k = 0; k < 2; ++k) {
                const double a = ref.out[offRef + 2 * s + k];
                const double b = got.out[offGot + 2 * s + k];
                if (std::bit_cast<uint64_t>(a) == std::bit_cast<uint64_t>(b)) continue;
                mark(c, s);
                double diff = std::fabs(a - b);
                if (std::isnan(diff)) diff = std::numeric_limits<double>::infinity();
                d.maxAbsDiff = std::max(d.maxAbsDiff, diff);
            }
        }
        offRef += 2 * nRef;
        offGot += 2 * nGot;
    }
    if (ref.errors.size() != got.errors.size()) mark(calls, 0);
    return d;
}

}  // namespace lyradsp_test
