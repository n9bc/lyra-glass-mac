// LyraDSP tests: the calling thread's FPCR.FZ (flush-to-zero) bit.
//
// Stock WDSP sets FZ on the thread that calls OpenChannel (channel.c:100,
// _MM_SET_FLUSH_ZERO_MODE).  Every driver case clears it first, so each case
// starts from the same floating-point environment whatever ran before it.
#pragma once

#include <cstdint>

#if !defined(__aarch64__)
#error "fp_env.h reads and writes FPCR, which exists on arm64 only"
#endif

namespace lyradsp_test {

inline constexpr uint64_t kFpcrFz = uint64_t{1} << 24;   // FPCR bit 24: FZ

inline uint64_t readFpcr()
{
    uint64_t v;
    __asm__ __volatile__("mrs %0, fpcr" : "=r"(v) : : "memory");
    return v;
}

inline void writeFpcr(uint64_t v)
{
    __asm__ __volatile__("msr fpcr, %0" : : "r"(v) : "memory");
}

// True when flush-to-zero is on for the calling thread.
inline bool callerFz() { return (readFpcr() & kFpcrFz) != 0; }

// Turn flush-to-zero on or off for the calling thread; other FPCR bits stay.
inline void setCallerFz(bool on)
{
    const uint64_t v = readFpcr();
    writeFpcr(on ? (v | kFpcrFz) : (v & ~kFpcrFz));
}

}  // namespace lyradsp_test
