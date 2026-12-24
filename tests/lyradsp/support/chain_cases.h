// LyraDSP tests: the chain cases the reference runner records and later
// tasks compare against.  Each case drives WDSP through wdsp.h, so which
// WDSP runs is decided by what the executable links.
#pragma once

#include <cstdint>
#include <span>
#include <string_view>
#include <vector>

namespace lyradsp_test {

// One entry per fexchange0 (or external) call.
struct CaseOutput {
    std::vector<int32_t>  errors;
    std::vector<uint32_t> outComplex;   // complex samples written by that call; a real output is stored as I, Q = 0
    std::vector<double>   out;          // every call's output, interleaved I/Q, concatenated
};

enum class CaseKind { Rx, Tx, External, Smoke };   // Smoke: run, never compared

struct ChainCase {
    const char *name;
    CaseKind kind;
    CaseOutput (*run)();
};

// Fixed order; Smoke cases last.  Phase 0 holds rx_usb alone.
std::span<const ChainCase> chainCases();

// nullptr when no case has that name.
const ChainCase *findCase(std::string_view name);

// "rx", "tx", "external" or "smoke".
const char *caseKindName(CaseKind kind);

}  // namespace lyradsp_test
