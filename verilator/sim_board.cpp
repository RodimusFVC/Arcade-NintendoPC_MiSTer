// NintendoPC full-board sim. The shared driver (load, run, PPM capture, input map) is common/mister_sim.h;
// this file is the board_tb port wiring.
#include "Vboard_tb.h"
#include "common/mister_sim.h"

struct Core : ms::Board<Vboard_tb, Core> {
    static constexpr int  ports = 6, map_at = 16, W = 320, H = 270;
    static constexpr long clk_hz = 42954545;                  // rtl/pll: outclk_0
    // as on MiSTer: the MRA sends index 1 (game-ID block) before index 0 and the top latches variant / core byte / flags
    // from it, so the variant is valid during the ROM download
    void pre_load(Vboard_tb *t, const ms::Bytes &cfg) { t->variant = cfg[0]; t->core_byte = cfg[2]; t->flags2 = cfg[3]; }
    // index 1 (game-ID block: the dispatcher keeps the ROM layout bytes from 64) is sent first, as in the MRA
    std::vector<std::pair<int, ms::Bytes>> downloads(const ms::Bytes &img) { return {{1, cfg}, {0, img}}; }
    void set_index(Vboard_tb *t, int i) { t->ioctl_index = i; }
    void post_load(Vboard_tb *t, const ms::Bytes &cfg) { t->variant = cfg[0]; }
    void in_ports(Vboard_tb *t, const int *p)
    {
        t->in0 = p[0]; t->in1 = p[1]; t->in2 = p[2]; t->in3 = p[3]; t->in4 = p[4]; t->in5 = p[5];
    }
};

int main(int argc, char **argv) { Core c; return ms::run<Vboard_tb>(argc, argv, "pc_smb", c); }
