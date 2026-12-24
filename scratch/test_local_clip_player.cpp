// Unit test for lyra::tx::LocalClipPlayer's render step (no audio device):
// it copies the clip, pads the tail with silence, reports progress, and
// marks itself finished once the clip has played out.
//   ctest --test-dir build -R local_clip_player

#include "tx/LocalClipPlayer.h"

#include <cstdio>
#include <vector>

static int g_fail = 0;
#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond);   \
            ++g_fail;                                                      \
        }                                                                  \
    } while (0)

int main()
{
    using lyra::tx::LocalClipPlayer;

    LocalClipPlayer p;
    p.load({1, 2, 3, 4, 5});
    CHECK(!p.finished());
    CHECK(p.progress() == 0.0);

    int16_t out[4] = {9, 9, 9, 9};
    CHECK(p.render(out, 4) == 4);
    CHECK(out[0] == 1 && out[3] == 4);
    CHECK(!p.finished());
    CHECK(p.progress() > 0.79 && p.progress() < 0.81);

    // Last sample, then silence; finished once the clip is exhausted.
    CHECK(p.render(out, 4) == 1);
    CHECK(out[0] == 5 && out[1] == 0 && out[2] == 0 && out[3] == 0);
    CHECK(p.finished());
    CHECK(p.progress() == 1.0);

    // An empty clip is finished straight away.
    LocalClipPlayer e;
    e.load({});
    CHECK(e.finished());

    if (g_fail == 0) std::puts("local_clip_player: all passed");
    return g_fail == 0 ? 0 : 1;
}
