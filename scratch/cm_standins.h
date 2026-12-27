// Stand-ins for WDSP and the router, so that a test can run the real ChannelMaster files
// (src/wire/CMaster.cpp and what it calls) with no WDSP, no network and no Qt.  Also the
// small case runner: each case runs in its own process, as a fault may crash it.
// For one .cpp per program: it defines the WDSP pointers.  macOS only.
#pragma once

#include "wire/AAMix.h"
#include "wire/CMaster.h"
#include "wire/Router.h"
#include "wire/wdspcalls.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

namespace lyra::wire {

// What the stand-in modulator puts out: never 0, so that silence can only come from Lyra.
inline double txSample(int i) { return 0.001 * (i + 1); }

// Called by the stand-in resampler, if set.
inline void (*gInResampler)() = nullptr;

void (*OpenChannel)(int, int, int, int, int, int, int, int, double, double, double, double, int) =
    [](int, int, int, int, int, int, int, int, double, double, double, double, int) {};
void (*CloseChannel)(int) = [](int) {};
void (*SetInputBuffsize)(int, int) = [](int, int) {};
void (*SetInputSamplerate)(int, int) = [](int, int) {};
void (*SetOutputSamplerate)(int, int) = [](int, int) {};
void (*fexchange0)(int, double *, double *, int *) = [](int, double *, double *out, int *error) {
    for (int i = 0; i < 2 * pcm->xmtr[0].ch_outsize; ++i) out[i] = txSample(i);
    *error = 0;
};
void (*XCreateAnalyzer)(int, int *, int, int, int, char *) =
    [](int, int *ok, int, int, int, char *) { *ok = 0; };
void (*DestroyAnalyzer)(int) = [](int) {};

RESAMPLE (*create_resample)(int, int, double *, double *, int, int, double, int, double) =
    [](int run, int size, double *in, double *out, int, int, double, int, double) {
        auto *r = static_cast<RESAMPLE>(calloc(1, sizeof(resample)));
        r->run = run; r->size = size; r->in = in; r->out = out;
        return r;
    };
void (*destroy_resample)(RESAMPLE) = [](RESAMPLE a) { free(a); };
void (*flush_resample)(RESAMPLE) = [](RESAMPLE) {};
int (*xresample)(RESAMPLE) = [](RESAMPLE) { if (gInResampler) gInResampler(); return 0; };

// Off, as in the app: with in == out it does nothing.
EER (*create_eer)(int, int, double *, double *, double *, int, double, double, int, double, double, int) =
    [](int run, int size, double *in, double *out, double *outM, int, double, double, int, double, double, int) {
        auto *e = static_cast<EER>(calloc(1, sizeof(eer)));
        e->run = run; e->size = size; e->in = in; e->out = out; e->outM = outM;
        return e;
    };
void (*destroy_eer)(EER) = [](EER a) { free(a); };
void (*xeer)(EER) = [](EER) {};
void (*pSetEERSize)(EER, int) = [](EER, int) {};
void (*pSetEERSamplerate)(EER, int) = [](EER, int) {};

void create_router(int) {}
void destroy_router(int, int) {}

// In cmsetup.cpp and CMaster.cpp, and in no header.
void SetRadioStructure(int cmSTREAM, int cmRCVR, int cmXMTR, int cmSubRCVR, int cmNspc, int *cmSPC,
                       int *cmMAXInbound, int cmMAXInRate, int cmMAXAudioRate, int cmMAXTxOutRate);
void set_cmdefault_rates(int *xcm_inrates, int aud_outrate, int *rcvr_ch_outrates, int *xmtr_ch_outrates);
void create_xmtr();
void destroy_xmtr();

}  // namespace lyra::wire

namespace standins {

constexpr int kTxStream = 1;                                                 // stream 0 receives
constexpr int kBlock = 64;                                                   // samples, at 48 kHz

// As EngineHost::buildCore() and buildRadioLayer() do.  `outbound` gets the transmit I/Q.
inline void openRadio(void (*outbound)(int, int, double *)) {
    using namespace lyra::wire;
    int spc[cmMAXspc] = {0, 0}, inbound[2] = {256, 256};
    int in[2] = {48000, 48000}, rx[1] = {48000}, tx[1] = {48000};
    SetRadioStructure(2, 1, 1, 1, 0, spc, inbound, 384000, 48000, 192000);
    set_cmdefault_rates(in, 48000, rx, tx);
    create_cmaster();
    create_xmtr();
    SendpOutboundTx(outbound);
}

inline int gFails = 0;
inline void check(bool ok, const char *what) {
    printf("  %s: %s\n", ok ? "ok" : "FAIL", what);
    fflush(stdout);
    if (!ok) ++gFails;
}

using Clock = std::chrono::steady_clock;
inline int msSince(Clock::time_point t) {
    return int(std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - t).count());
}

struct Case { const char *name; void (*run)(); };

template <std::size_t N> int runCases(int argc, char **argv, const Case (&cases)[N]) {
    if (argc == 2) {
        alarm(60);                                                           // a hang fails too
        for (const Case &c : cases)
            if (!strcmp(c.name, argv[1])) { c.run(); return gFails ? 1 : 0; }
        return 2;
    }
    int bad = 0;
    for (const Case &c : cases) {
        printf("%s\n", c.name);
        fflush(stdout);
        char *args[] = {argv[0], const_cast<char *>(c.name), nullptr};
        pid_t pid = 0;
        int st = -1;
        if (posix_spawn(&pid, argv[0], nullptr, nullptr, args, environ) == 0) waitpid(pid, &st, 0);
        if (st == 0) continue;
        ++bad;
        if (WIFSIGNALED(st)) printf("  FAIL: ended by signal %d (%s)\n", WTERMSIG(st), strsignal(WTERMSIG(st)));
        fflush(stdout);
    }
    printf("%s: %d of %zu cases failed\n", bad ? "FAIL" : "PASS", bad, N);
    return bad ? 1 : 0;
}

}  // namespace standins
