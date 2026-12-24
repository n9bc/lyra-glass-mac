// LyraDSP tests: golden files and their comparison.
//
// Format, little-endian:
//   magic "LYRAGLD1"   8 bytes
//   format version     uint32, 1
//   call count N       uint64
//   N x int32          each call's error
//   N x uint32         each call's complex-sample count
//   the outputs        interleaved double I/Q, every call's in order
#pragma once

#include "chain_cases.h"

#include <cstddef>
#include <filesystem>
#include <string>

namespace lyradsp_test {

bool writeGolden(const std::filesystem::path &path, const CaseOutput &out, std::string *err);
bool readGolden(const std::filesystem::path &path, CaseOutput *out, std::string *err);

// identical: same call count, errors, sample counts and samples, bit for bit;
// then firstCall, firstSample and maxAbsDiff are all 0.
// If either output is malformed (its errors and outComplex disagree on the
// call count, or out is not 2 x the sum of outComplex doubles), the result is
// {false, 0, 0, infinity}.
// Otherwise the calls both outputs hold are compared in order.  firstCall /
// firstSample give the first call whose error or count differs (sample 0) or
// the first sample that differs (a complex-sample index within that call),
// whichever comes first; if the call counts differ and nothing earlier did,
// firstCall is the shorter count and firstSample 0.  maxAbsDiff is the largest
// |ref - got| over the samples both hold in those calls (infinity where a NaN
// is involved), so it stays 0 when only errors or counts differ.
struct OutputDiff {
    bool identical;
    std::size_t firstCall, firstSample;
    double maxAbsDiff;
};
OutputDiff compareOutputs(const CaseOutput &ref, const CaseOutput &got);

}  // namespace lyradsp_test
