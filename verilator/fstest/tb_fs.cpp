// raster 341 x 262 dots, ce_pix every 8 clk, visible 256 x 240; pixel = (frame, x, y) code; checks every output pixel
#include "Vtb_fs.h"
#include <cstdio>
#include <cstdlib>
#include <map>
static uint32_t code(int f, int x, int y) { return ((f & 0xFF) << 16) | ((y & 0xFF) << 8) | (x & 0xFF); }
int main(int argc, char **argv) {
    Vtb_fs t; int frames = argc > 1 ? atoi(argv[1]) : 40; srand(7);
    auto tick = [&]() { t.clk = 0; t.eval(); t.clk = 1; t.eval(); };
    t.reset = 1; t.ce_pix = 0; t.freeze = 0; t.flip = 0; t.busy_rnd = 0; t.hbl_in = 1; t.vbl_in = 1;
    for (int i = 0; i < 20; i++) tick();
    t.reset = 0;
    // per-frame plan: frame f mode is sampled at the vblank before it (the end of frame f-1)
    auto plan = [](int f, bool &fz, bool &fl) {
        fz = (f >= 12 && f < 18) || (f >= 30 && f < 34); fl = (f >= 6 && f < 15) || (f >= 22 && f < 33); };
    long bad = 0, chk = 0; int last_complete = -1;
    struct In { bool v; int f, x, y; } prev{false, 0, 0, 0};
    bool st_fz = false, st_fl = false; int frozen_src = -1;
    std::map<int, int> badf;
    for (int f = 0; f < frames; f++) {
        bool fz, fl; plan(f, fz, fl);
        for (int y = 0; y < 262; y++) for (int x = 0; x < 341; x++) {
            bool vis = x < 256 && y < 240;
            // freeze / flip set during the line before the vblank of the previous frame: here, from line 245 of f-1
            if (y == 100) { bool nfz, nfl; plan(f + 1, nfz, nfl); t.freeze = nfz; t.flip = nfl; }
            for (int c = 0; c < 8; c++) {
                t.busy_rnd = (rand() % 4) == 0;
                t.ce_pix = c == 0; t.hbl_in = x >= 256; t.vbl_in = y >= 240; t.din = code(f, x, y);
                tick();
                if (c == 0) {
                    prev = {vis, f, x, y};     // dout now = this ce_pix's pixel (registered at this edge)
                    if (prev.v) {
                        uint32_t exp; int pf = prev.f;
                        bool sfz = st_fz, sfl = st_fl;
                        if (!sfz && !sfl) exp = code(pf, prev.x, prev.y);
                        else {
                            int src = sfz ? frozen_src : pf - 1;
                            exp = sfl ? code(src, 255 - prev.x, 239 - prev.y) : code(src, prev.x, prev.y);
                        }
                        chk++;
                        if (t.dout != exp) { if (bad < 8) printf("frame %d (%d,%d) fz %d fl %d: out %06x exp %06x\n", pf, prev.x, prev.y, sfz, sfl, t.dout, exp); bad++; badf[pf]++; }
                    }
                }
            }
        }
        // the mode of frame f+1 (sampled at this vblank): freeze keeps the last complete frame
        bool nfz, nfl; plan(f + 1, nfz, nfl);
        if (!st_fz) last_complete = f;            // frame f was written (not frozen) and completes now
        if (nfz && !st_fz) frozen_src = last_complete;
        st_fz = nfz; st_fl = nfl;
    }
    printf("%ld pixels checked, %ld wrong", chk, bad);
    for (auto &k : badf) printf(" [f%d: %d]", k.first, k.second);
    printf("\n");
    return bad != 0;
}
