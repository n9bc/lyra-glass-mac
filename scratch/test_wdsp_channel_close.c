/* Offline test: closing a WDSP channel waits for the channel's thread to end.  Upstream
 * waits 25 ms and frees everything, whether the thread is done or not
 * (third_party/wdsp_posix/channel-close.patch).
 *
 * This is WDSP's own channel.c, with stand-ins for all it calls.  The stand-in for the
 * thread stays HOLD_MS longer than it was told to, and the stand-ins for freeing look
 * whether it is still there.  Nothing is really freed, so upstream's channel.c fails here
 * and does not crash.
 *   build: cmake --build build --target test_wdsp_channel_close
 *   run:   build/test_wdsp_channel_close
 *
 * To see it fail, link it with upstream's channel.c:
 *   S="build/wdsp-macos/OpenHPSDR-wdsp/wdsp 2.11/Source"
 *   clang -std=gnu11 -include src/lyradsp/wdsp_static_prefix.h -w \
 *     -Ithird_party/wdsp_posix/include -I"$S" -I/opt/homebrew/opt/fftw/include \
 *     -o /tmp/close_upstream scratch/test_wdsp_channel_close.c "$S/channel.c"
 */
#include "comm.h"

#define HOLD_MS 200

/* How the thread ends.  Each case has a channel of its own, so none sees another's thread. */
enum { BY_RETURN, BY_ENDTHREAD, SIGNAL_TAKEN, REOPEN_RETURN, REOPEN_ENDTHREAD, REBUFFER, CASES };

static iob g_io[CASES];
static volatile long g_threads[CASES];     /* wdspmain threads running */
static volatile long g_started[CASES];
static volatile long g_freed_early[CASES]; /* frees with the thread still running */
static volatile long g_frees[CASES];
static int g_failures = 0;

static long now(volatile long *v) { return InterlockedOr(v, 0); }

static void check(const char *name, int ok)
{
    printf("  %-60s %s\n", name, ok ? "PASS" : "FAIL");
    fflush(stdout);
    if (!ok) ++g_failures;
}

/* The loop of main.c. */
void wdspmain(void *pargs)
{
    const int c = (int)(uintptr_t)pargs;
    InterlockedIncrement(&g_threads[c]);
    InterlockedIncrement(&g_started[c]);
    while (_InterlockedAnd(&ch[c].run, 1)) {
        WaitForSingleObject(ch[c].iob.pd->Sem_BuffReady, INFINITE);
        const int told = !_InterlockedAnd(&ch[c].run, 1);
        /* flush_iobuffs() empties this semaphore, so it can take the closer's signal. */
        if (told && c == SIGNAL_TAKEN)
            WaitForSingleObject(ch[c].iob.pd->Sem_BuffReady, INFINITE);
        EnterCriticalSection(&ch[c].csDSP);
        if (told) {
            Sleep(HOLD_MS);
            if (c == BY_ENDTHREAD || c == REOPEN_ENDTHREAD) {
                /* As in dexchange(): csDSP stays locked. */
                InterlockedDecrement(&g_threads[c]);
                _endthread();
            }
        }
        LeaveCriticalSection(&ch[c].csDSP);
    }
    InterlockedDecrement(&g_threads[c]);
}

static void freeing(int c)
{
    InterlockedIncrement(&g_frees[c]);
    if (now(&g_threads[c])) InterlockedIncrement(&g_freed_early[c]);
}

void destroy_main(int c)    { freeing(c); }
void destroy_iobuffs(int c) { freeing(c); }

void create_iobuffs(int c)
{
    if (!g_io[c].Sem_BuffReady) g_io[c].Sem_BuffReady = CreateSemaphore(0, 0, 1000, 0);
    g_io[c].channel = c;
    InterlockedAnd(&g_io[c].exec_bypass, 0);
    ch[c].iob.pc = ch[c].iob.pd = ch[c].iob.pe = ch[c].iob.pf = &g_io[c];
}

/* The rest of what channel.c calls. */
void create_main(int c)              { (void)c; }
void flush_main(int c)               { (void)c; }
void flush_iobuffs(int c)            { (void)c; }
void setInputSamplerate_main(int c)  { (void)c; }
void setOutputSamplerate_main(int c) { (void)c; }
void setDSPSamplerate_main(int c)    { (void)c; }
void setDSPBuffsize_main(int c)      { (void)c; }
void create_slews(IOB a)             { (void)a; }
void destroy_slews(IOB a)            { (void)a; }
void flush_slews(IOB a)              { (void)a; }

/* Lyra's receive channel, and a thread that is up and waiting. */
static void open_channel(int c)
{
    const long before = now(&g_started[c]);
    OpenChannel(c, 1024, 4096, 192000, 48000, 48000, 0, 1, 0.010, 0.025, 0.000, 0.010, 1);
    for (int ms = 0; now(&g_started[c]) == before && ms < 2000; ++ms) Sleep(1);
}

static int clean(int c, long frees)
{
    return now(&g_frees[c]) == frees && now(&g_freed_early[c]) == 0;
}

int main(void)
{
    printf("test_wdsp_channel_close\n");
    alarm(60);   /* a close that never comes back is a failure too */

    open_channel(BY_RETURN);
    CloseChannel(BY_RETURN);
    check("close waits for a thread that returns", clean(BY_RETURN, 2));

    open_channel(BY_ENDTHREAD);
    CloseChannel(BY_ENDTHREAD);
    check("close waits for a thread that ends in _endthread()", clean(BY_ENDTHREAD, 2));

    open_channel(SIGNAL_TAKEN);
    CloseChannel(SIGNAL_TAKEN);
    check("close wakes a thread whose signal a flush took", clean(SIGNAL_TAKEN, 2));

    /* A late thread that finds `run` set again would live on beside the new one. */
    for (int c = REOPEN_RETURN; c <= REOPEN_ENDTHREAD; ++c) {
        const char *how = c == REOPEN_RETURN ? "return" : "_endthread()";
        char name[80];
        open_channel(c);
        CloseChannel(c);
        open_channel(c);
        Sleep(2 * HOLD_MS);
        snprintf(name, sizeof name, "one thread after close and re-open, %s", how);
        check(name, now(&g_started[c]) == 2 && now(&g_threads[c]) == 1);
        CloseChannel(c);
        snprintf(name, sizeof name, "and the second close waits too, %s", how);
        check(name, clean(c, 4) && now(&g_threads[c]) == 0);
    }

    /* The setters that rebuild the buffers use the same wait. */
    open_channel(REBUFFER);
    SetInputBuffsize(REBUFFER, 512);
    check("a new buffer size waits for the thread", clean(REBUFFER, 1));
    CloseChannel(REBUFFER);
    check("and the close after it", clean(REBUFFER, 3));

    printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "ALL PASS",
           g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
