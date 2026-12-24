// LyraDSP Phase 0: does a new thread inherit the creator's FPCR.FZ bit?
// Stock WDSP sets flush-to-zero on a channel's calling thread; design
// section 6 depends on whether the DSP threads it starts see FZ = 1 too.
//   exit 0 pass, 1 fail, 2 environment problem.
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

#include <intrin.h>    // shim: _MM_SET_FLUSH_ZERO_MODE
#include <process.h>   // shim: _beginthread

static int g_failures = 0;

static void check(const char *name, int ok)
{
    printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

static int read_fz(void)
{
    uint64_t fpcr;
    __asm__ __volatile__("mrs %0, fpcr" : "=r"(fpcr));
    return (int)((fpcr >> 24) & 1);
}

static dispatch_semaphore_t g_done;
static volatile int g_fz;

static void shim_thread(void *arg)
{
    (void)arg;
    g_fz = read_fz();
    dispatch_semaphore_signal(g_done);
}

static void *raw_thread(void *arg)
{
    (void)arg;
    g_fz = read_fz();
    dispatch_semaphore_signal(g_done);
    return NULL;
}

int main(void)
{
    g_done = dispatch_semaphore_create(0);
    if (!g_done) { fprintf(stderr, "cannot create semaphore\n"); return 2; }

    _MM_SET_FLUSH_ZERO_MODE(_MM_FLUSH_ZERO_ON);
    check("main thread reads FZ = 1 after _MM_SET_FLUSH_ZERO_MODE(ON)", read_fz() == 1);

    g_fz = -1;
    if (_beginthread(shim_thread, 0, NULL) == (uintptr_t)-1) return 2;
    dispatch_semaphore_wait(g_done, DISPATCH_TIME_FOREVER);
    printf("  observed: _beginthread child FZ = %d\n", g_fz);
    check("_beginthread child reads FZ = 0", g_fz == 0);

    g_fz = -1;
    pthread_t t;
    if (pthread_create(&t, NULL, raw_thread, NULL) != 0) return 2;
    dispatch_semaphore_wait(g_done, DISPATCH_TIME_FOREVER);
    pthread_join(t, NULL);
    printf("  observed: pthread_create child FZ = %d\n", g_fz);
    check("pthread_create child reads FZ = 0", g_fz == 0);

    g_fz = -1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        g_fz = read_fz();
        dispatch_semaphore_signal(g_done);
    });
    dispatch_semaphore_wait(g_done, DISPATCH_TIME_FOREVER);
    printf("  observed: dispatch global-queue block FZ = %d\n", g_fz);
    check("dispatch global-queue block reads FZ = 0", g_fz == 0);

    if (g_failures)
        printf("FZ is inherited: design section 6 then requires LyraDSP to copy "
               "stock WDSP's FZ per DSP-thread start.\n");
    return g_failures ? 1 : 0;
}
