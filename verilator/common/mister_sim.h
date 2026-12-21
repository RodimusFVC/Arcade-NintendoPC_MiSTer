// mister_sim.h - shared driver for MiSTer full-board Verilator harnesses.
// MASTER COPY lives in VerilatorMaster_MiSTer/common/ - edit it there, then sync.sh it into each core.
//
// Port contract for the core's board_tb (all names fixed):
//   in:  clk reset crt_flip ioctl_addr ioctl_dout ioctl_wr0
//   out: video_r video_g video_b video_hblank video_vblank ce_pix
//        audio, cpu_addr, cpu_m1 - unless the core replaces samples() / pc() / m1()
// Work folder, OUTSIDE every repo: <folder holding the core>/verilator_local_files/<core folder name>/
//   ($MS_WORK replaces <folder holding the core>/verilator_local_files). It holds roms/ (bundle cache, rebuilt on
//   demand) and out/ (frames, WAVs). Both are ROM-derived, so they must never be inside the core's verilator/ tree.
//   $MS_ROMS / $MS_OUT override the two folders directly.
// ROM bundle (in <work>/roms/ - NEVER in the master or the core tree):
//   <set>.idx0.bin = index-0 download, <set>.dip.bin = idle input/DIP bytes, <set>.idx1.bin = core config
//   whose bytes map_at.. are the MRA input map (one control id per input bit), as build_rom.py writes them.
//   A missing bundle is built on the spot by `python3 -B <root>/build_rom.py <set>` from the core's games/mame/.
//
// A core declares  struct MyCore : ms::Board<Vboard_tb, MyCore> { ... };  hides only the hooks/constants
// it needs, and calls  ms::run<Vboard_tb>(argc, argv, "<default set>", core).  README.md lists the hooks.
//
// LIVE-2026-10-29: live view. `make live` builds obj_live/ with -DMS_LIVE + SDL2; `obj_live/V<top> --live --set=<set>`
// opens a window, plays the audio (it paces the sim) and reads the keyboard into the fleet control ids (gen_mra CTL):
//   P1 arrows / LCtrl Space Z (B1) / LAlt X (B2) / LShift C (B3) / V (B4) / B N (B5 B6)   P2 R F D G / A S Q W
//   coin 5 6 7, start 1 2 3 4, tilt T, service 9, P pause, Esc quit.  --scale=N (3), --rot=0|90|180|270 (clockwise;
//   default = the set's MRA <rotation> under ../releases/, a core may override in opts()). Without MS_LIVE, --live
//   only prints how to build it.
#pragma once
#include <verilated.h>
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>
#include <map>
#include <functional>
#include <type_traits>
#include <algorithm>
#include <climits>
#include <cerrno>
#include <sys/stat.h>
#include <filesystem>
#include <fstream>
#include <sstream>
#ifdef MS_LIVE
#include <SDL.h>
#endif

namespace ms {

typedef std::vector<uint8_t> Bytes;

static Bytes slurp(const std::string &p)
{
    Bytes b; FILE *f = fopen(p.c_str(), "rb"); if (!f) return b;
    fseek(f, 0, SEEK_END); b.resize(ftell(f)); fseek(f, 0, SEEK_SET);
    if (fread(b.data(), 1, b.size(), f) != b.size()) b.clear(); fclose(f); return b;
}

// <folder holding the core>/verilator_local_files/<core folder name>, from the harness folder (root = <core>/verilator)
static std::string work_dir(const std::string &root)
{
    char buf[PATH_MAX]; std::string v = realpath(root.c_str(), buf) ? std::string(buf) : root;
    std::string core = v.substr(0, v.find_last_of('/'));
    std::string name = core.substr(core.find_last_of('/') + 1), above = core.substr(0, core.find_last_of('/'));
    const char *w = getenv("MS_WORK");
    return ((w && *w) ? std::string(w) : above + "/verilator_local_files") + "/" + name;
}

static void make_dirs(const std::string &path)                 // mkdir -p
{
    for (size_t i = 1; i <= path.size(); i++)
        if (i == path.size() || path[i] == '/') mkdir(path.substr(0, i).c_str(), 0755);
}

static long mtime(const std::string &p) { struct stat s; return stat(p.c_str(), &s) == 0 ? (long)s.st_mtime : -1; }

struct Press { int id, at, len; };                         // control id held for frames [at, at + len)

struct Opts {
    std::string set, root = ".", out, tag;
    int frames = 300, snap = 60, flip = 0, trace = 0, wav = 0, seq = 0;
    int coin_at = -1, coin_len = 4, start_at = -1, start_len = 4;
    int live = 0, scale = 3, rot = -1; bool frames_set = false, snap_set = false;   // live view (rot -1 = the core's default, else 0)
    std::vector<Press> press;
    std::vector<std::string> extra;                        // flags the shared driver does not know (core-specific)
    bool has(const char *f) const { for (auto &e : extra) if (e == f) return true; return false; }
};

// true (and value set) when a starts with prefix, e.g. arg(a, "--strace=", v)
static bool arg(const std::string &a, const char *prefix, std::string &value)
{
    std::string p(prefix);
    if (a.compare(0, p.size(), p) != 0) return false;
    value = a.substr(p.size()); return true;
}

static void parse(Opts &o, int argc, char **argv)
{
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if      (a.rfind("--set=", 0) == 0)     o.set = a.substr(6);
        else if (a.rfind("--root=", 0) == 0)    o.root = a.substr(7);                // harness dir (roms/, out/)
        else if (a.rfind("--tag=", 0) == 0)     o.tag = a.substr(6);                 // output names: out/<set><tag>_f....ppm
        else if (a.rfind("--frames=", 0) == 0)  { o.frames = atoi(a.c_str() + 9); o.frames_set = true; }
        else if (a == "--live")                 o.live = 1;                          // window + keyboard + audio (make live)
        else if (a.rfind("--scale=", 0) == 0)   o.scale = std::max(1, atoi(a.c_str() + 8));
        else if (a.rfind("--rot=", 0) == 0)     o.rot = atoi(a.c_str() + 6);         // live view rotation, clockwise
        else if (a.rfind("--snap=", 0) == 0)    { o.snap = atoi(a.c_str() + 7); o.snap_set = true; }
        else if (a == "--flip")                 o.flip = 1;
        else if (a.rfind("--coin=", 0) == 0)    o.coin_at = atoi(a.c_str() + 7);
        else if (a.rfind("--coinlen=", 0) == 0) o.coin_len = atoi(a.c_str() + 10);
        else if (a.rfind("--startlen=", 0) == 0) o.start_len = atoi(a.c_str() + 11);
        else if (a.rfind("--start=", 0) == 0)   o.start_at = atoi(a.c_str() + 8);
        else if (a.rfind("--trace=", 0) == 0)   o.trace = atoi(a.c_str() + 8);       // print M1 PCs for the first N frames
        else if (a == "--wav")                  o.wav = 1;                           // board audio -> out/<set><tag>.wav (48 kHz)
        else if (a.rfind("--seq=", 0) == 0)     o.seq = atoi(a.c_str() + 6);         // first N code fetch addresses, in order
        else if (a.rfind("--press=", 0) == 0) {                                     // <control id>@<frame>[:<frames held, 4>]
            Press p{0, 0, 4}; if (sscanf(a.c_str() + 8, "%d@%d:%d", &p.id, &p.at, &p.len) >= 2) o.press.push_back(p);
        }
        else if (a.rfind("--hold=", 0) == 0) {                                      // <control id>@<from>-<to>, to exclusive
            int id, f0, f1; if (sscanf(a.c_str() + 7, "%d@%d-%d", &id, &f0, &f1) == 3) o.press.push_back({id, f0, f1 - f0});
        }
        else                                    o.extra.push_back(a);
    }
    const char *eo = getenv("MS_OUT");
    o.out = (eo && *eo) ? std::string(eo) : work_dir(o.root) + "/out";
}

static void write_wav(const std::string &fn, const std::vector<int16_t> &wav, int channels, bool count_frames = false)
{
    FILE *f = fopen(fn.c_str(), "wb"); if (!f) { fprintf(stderr, "cannot write %s\n", fn.c_str()); return; }
    uint32_t n = wav.size() * 2, sr = 48000, br = 96000 * channels, c16 = 16, sz = 36 + n;
    uint16_t one = 1, ch = channels, blk = 2 * channels, bits = 16;
    fwrite("RIFF", 1, 4, f); fwrite(&sz, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f); fwrite(&c16, 4, 1, f);
    fwrite(&one, 2, 1, f); fwrite(&ch, 2, 1, f); fwrite(&sr, 4, 1, f); fwrite(&br, 4, 1, f);
    fwrite(&blk, 2, 1, f); fwrite(&bits, 2, 1, f); fwrite("data", 1, 4, f); fwrite(&n, 4, 1, f);
    fwrite(wav.data(), 2, wav.size(), f); fclose(f);
    printf("wrote %s (%zu samples)\n", fn.c_str(), count_frames ? wav.size() / channels : wav.size());
}

// Core hooks - all optional; a core (D) hides the ones it needs
inline bool live_held[64] = {};                            // control ids held on the keyboard (live view)

#ifdef MS_LIVE
struct Live {                                              // SDL window, keyboard -> control ids, audio out
    SDL_Window *win = nullptr; SDL_Renderer *ren = nullptr; SDL_Texture *tex = nullptr; SDL_AudioDeviceID aud = 0;
    int tw = 0, th = 0, scale = 3, rot = 0, ch = 1; bool paused = false; Uint32 t_last = 0; std::string title;
    std::vector<uint8_t> rbuf;
    bool init(const std::string &t, int sc, int r, int channels)
    {
        title = t; scale = sc; rot = ((r % 360) + 360) % 360; ch = channels;
        setvbuf(stdout, nullptr, _IOLBF, 0);               // console lines show while the window runs
        if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO) != 0) { fprintf(stderr, "SDL_Init: %s\n", SDL_GetError()); return false; }
        SDL_AudioSpec want{}, have{}; want.freq = 48000; want.format = AUDIO_S16SYS; want.channels = (Uint8)ch; want.samples = 1024;
        aud = SDL_OpenAudioDevice(nullptr, 0, &want, &have, 0);
        if (aud) SDL_PauseAudioDevice(aud, 0); else fprintf(stderr, "no audio device: %s (video only)\n", SDL_GetError());
        printf("live: P1 arrows + LCtrl/Space/Z, LAlt/X, LShift/C, V | P2 RFDG + A S Q W | coin 5 6 7 | start 1 2 3 4 | P pause | Esc quit\n");
        return true;
    }
    void keys()
    {
        const Uint8 *k = SDL_GetKeyboardState(nullptr);
        static const struct { int id; SDL_Scancode a, b, c; } map[] = {
            {1, SDL_SCANCODE_UP}, {2, SDL_SCANCODE_DOWN}, {3, SDL_SCANCODE_LEFT}, {4, SDL_SCANCODE_RIGHT},
            {5, SDL_SCANCODE_LCTRL, SDL_SCANCODE_SPACE, SDL_SCANCODE_Z}, {6, SDL_SCANCODE_LALT, SDL_SCANCODE_X},
            {7, SDL_SCANCODE_LSHIFT, SDL_SCANCODE_C}, {8, SDL_SCANCODE_V}, {32, SDL_SCANCODE_B}, {33, SDL_SCANCODE_N},
            {9, SDL_SCANCODE_R}, {10, SDL_SCANCODE_F}, {11, SDL_SCANCODE_D}, {12, SDL_SCANCODE_G},
            {13, SDL_SCANCODE_A}, {14, SDL_SCANCODE_S}, {15, SDL_SCANCODE_Q}, {16, SDL_SCANCODE_W},
            {17, SDL_SCANCODE_5}, {18, SDL_SCANCODE_6}, {23, SDL_SCANCODE_7},
            {19, SDL_SCANCODE_1}, {20, SDL_SCANCODE_2}, {26, SDL_SCANCODE_3}, {27, SDL_SCANCODE_4},
            {21, SDL_SCANCODE_T}, {22, SDL_SCANCODE_9}};
        for (auto &m : map) live_held[m.id] = k[m.a] || (m.b && k[m.b]) || (m.c && k[m.c]);
    }
    bool poll()                                            // false = quit
    {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            if (e.type == SDL_QUIT) return false;
            if (e.type == SDL_KEYDOWN && !e.key.repeat) {
                if (e.key.keysym.scancode == SDL_SCANCODE_ESCAPE) return false;
                if (e.key.keysym.scancode == SDL_SCANCODE_P) { paused = !paused; if (aud) SDL_ClearQueuedAudio(aud); }
            }
        }
        keys();
        return true;
    }
    void show(const std::vector<uint8_t> &fb, int fbw, int w, int h, int frame)
    {
        if (w <= 0 || h <= 0) return;
        const bool sw = rot == 90 || rot == 270; const int ow = sw ? h : w, oh = sw ? w : h;
        if (!win) {
            win = SDL_CreateWindow(title.c_str(), SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, ow * scale, oh * scale,
                                   SDL_WINDOW_RESIZABLE);
            ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
            if (!ren) ren = SDL_CreateRenderer(win, -1, 0);
            SDL_RenderSetLogicalSize(ren, ow, oh);
        }
        if (!tex || tw != ow || th != oh) {
            if (tex) SDL_DestroyTexture(tex);
            tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_RGB24, SDL_TEXTUREACCESS_STREAMING, ow, oh); tw = ow; th = oh;
            SDL_RenderSetLogicalSize(ren, ow, oh);
        }
        rbuf.resize((size_t)ow * oh * 3);
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            int dx = x, dy = y;
            if (rot == 90)  { dx = h - 1 - y; dy = x; }
            if (rot == 180) { dx = w - 1 - x; dy = h - 1 - y; }
            if (rot == 270) { dx = y; dy = w - 1 - x; }
            memcpy(&rbuf[((size_t)dy * ow + dx) * 3], &fb[((size_t)y * fbw + x) * 3], 3);
        }
        SDL_UpdateTexture(tex, nullptr, rbuf.data(), ow * 3);
        SDL_RenderClear(ren); SDL_RenderCopy(ren, tex, nullptr, nullptr); SDL_RenderPresent(ren);
        if (frame % 60 == 0) {
            Uint32 now = SDL_GetTicks();
            if (t_last) { char t[256]; snprintf(t, sizeof t, "%s  -  frame %d, %.1f fps%s", title.c_str(), frame,
                                                60000.0 / std::max<Uint32>(1, now - t_last), paused ? " (paused)" : "");
                          SDL_SetWindowTitle(win, t); }
            t_last = now;
        }
    }
    void audio(std::vector<int16_t> &s)                    // queue this frame's samples; wait while > ~3 frames are queued
    {
        if (aud && !s.empty()) {
            SDL_QueueAudio(aud, s.data(), (Uint32)(s.size() * 2));
            const Uint32 hi = 48000 / 60 * 3 * 2 * ch;
            while (SDL_GetQueuedAudioSize(aud) > hi) SDL_Delay(1);
        }
        s.clear();
    }
    ~Live() { if (aud) SDL_CloseAudioDevice(aud); if (tex) SDL_DestroyTexture(tex); if (ren) SDL_DestroyRenderer(ren);
              if (win) SDL_DestroyWindow(win); SDL_Quit(); }
};
#endif

template <class V, class D> struct Board {
    static constexpr int  ports    = 4;                    // input/DIP bytes in .dip.bin, handed to in_ports()
    static constexpr int  map_at   = 16;                   // .idx1.bin offset of the MRA input map (ports * 8 ids)
    static constexpr int  cfg_min  = -1;                   // minimum .idx1.bin size; -1 = map_at + ports * 8
    static constexpr int  W = 320, H = 256;                // raster capture limit
    static constexpr int  pc_cap   = 400;                  // PCs printed per traced frame
    static constexpr int  channels = 1;                    // WAV channels pushed by samples()
    static constexpr long clk_hz   = 49152000;             // board_tb clk, for the 48 kHz audio decimator
    static constexpr int  settle   = 256;                  // clocks after the download, reset still held
    static constexpr bool builtin_load   = true;           // false: skip reset/download/settle (the core's start() does it)
    static constexpr bool run_frames     = true;           // false: skip the shared frame loop (the core's start() runs)
    static constexpr bool frame_on_clock = false;          // true: detect the vblank edge on every clock, not every ce_pix
    static constexpr bool line_reset     = false;          // true: also forget a half-drawn line at frame end
    static constexpr bool snap_full      = false;          // true: snapshots are always W x H (no crop to the drawn area)
    static constexpr bool wav_count_frames = false;        // true: "wrote ... (N samples)" counts frames, not int16s
    static constexpr bool needs_image    = true;           // false: no index-0 image required (cores with their own loader)
    static constexpr bool rebuild_stale  = true;           // rebuild a bundle older than build_rom.py / mra_image.py / gen_mra.py

    // filled in by run() before the first hook that needs them
    Opts *o = nullptr;                                     // hooks may change it (e.g. o->frames)
    int argc = 0; char **argv = nullptr;                   // the raw command line
    bool stop = false;                                     // a hook sets it to end the run after this clock
    int  ras_x = 0, ras_y = 0; bool ras_in_line = false;   // the shared raster position (read-only for hooks)
    std::string roms;                                      // resolved ROM bundle folder (outside the tree)
    std::string work;                                      // this core's work folder (outside the tree)
    Bytes cfg, dip;                                        // .idx1.bin, .dip.bin
    std::function<void()> tick_clk;                        // one board clock, for hooks that run the board themselves

    D &self() { return *static_cast<D *>(this); }
    Bytes rom(const char *suffix) const { return slurp(roms + "/" + o->set + suffix); }   // e.g. rom(".idx5.bin")
    bool pressed(int id, int frame) const                  // is control <id> held this frame (coin / start / press / hold)?
    {
        bool on = (id == 17 && o->coin_at >= 0 && frame >= o->coin_at && frame < o->coin_at + o->coin_len) ||
                  (id == 19 && o->start_at >= 0 && frame >= o->start_at && frame < o->start_at + o->start_len);
        for (auto &p : o->press) on |= id == p.id && frame >= p.at && frame < p.at + p.len;
        on |= id > 0 && id < 64 && live_held[id];
        return on && id;
    }

    void defaults(Opts &) {}                               // before the command line is parsed (default set, frames, coin_len...)
    void opts(Opts &) {}                                   // after parsing: read o.extra, env overrides
    Bytes image() { return rom(".idx0.bin"); }             // the index-0 download
    std::vector<std::pair<int, Bytes>> downloads(const Bytes &img) { return {{0, img}}; }   // (MRA index, bytes), in send order
    void set_index(V *, int) {}                            // before each download: steer the core's index input
    void after_index(V *, int, size_t) {}                  // after each download's bytes (index, byte count)
    void pre_release(V *) {}                               // after the settle clocks, reset still held
    void pre_load(V *, const Bytes &) {}                   // before the index-0 download (reset held)
    void post_load(V *, const Bytes &) {}                  // after the download, before reset release
    void start(V *) {}                                     // after reset release, before the first frame
    void in_ports(V *, const int *) {}                     // drive the board's input/DIP ports
    void inputs(V *, int frame, int *port)                 // this frame's port bytes: idle values, presses through the MRA map
    {
        for (int p = 0; p < D::ports; p++) port[p] = dip[p];
        for (int k = 0; k < D::ports * 8; k++) if (pressed(cfg[D::map_at + k], frame)) port[k / 8] ^= 1 << (k % 8);
    }
    void before_clock(V *, int) {}                         // every clock, before it
    void after_clock(V *, int) {}                          // every clock, right after it (before audio / CPU sampling)
    void tick(V *, int) {}                                 // every clock, after audio / CPU sampling
    void pix(V *, int) {}                                  // every ce_pix, before the frame-end check
    void frame_end(V *, int) {}                            // every frame, after the --trace line (declare int &frame to change the count;
                                                           // inputs() may take int &frame too)
    std::string snap_info(V *) { return ""; }              // extra text on the "frame N WxH" snapshot line
    void snap_line(V *t, int frame, const std::string &, int w, int h)   // the whole snapshot line (path = file written)
    {
        printf("frame %4d  %dx%d%s\n", frame, w, h, self().snap_info(t).c_str());
    }
    std::string info(V *) { return ""; }                   // extra text on the standard --trace line
    void trace_line(V *t, int frame, const std::map<int, int> &pcs)   // the --trace line (cores with their own format hide this)
    {
        printf("frame %d%s %zu PCs:", frame, self().info(t).c_str(), pcs.size());
        int n = 0; for (auto &p : pcs) { if (n++ < D::pc_cap) printf(" %04X", p.first); } printf("\n");
    }
    const char *seq_tag(V *) { return ""; }                // prefix on --seq lines
    bool m1(V *t) { return t->cpu_m1; }                    // instruction-fetch strobe for --trace / --seq
    int  pc(V *t) { return t->cpu_addr; }
    void samples(V *t, std::vector<int16_t> &w) { w.push_back(t->audio); }   // one 48 kHz frame (channels samples)
    void finish(V *) {}                                    // after the last frame, before the WAV is written
    void after_wav(V *) {}                                 // the very end, after the WAV is written
};

// live view rotation from the set's MRA (<root>/../releases/**/*.mra with <setname>set</setname>):
// "vertical (cw)" -> 90, "vertical (ccw)" -> 270, anything else / no MRA -> 0
static int mra_rot(const std::string &root, const std::string &set)
{
    namespace fs = std::filesystem;
    std::error_code ec; const fs::path rel = fs::path(root) / ".." / "releases";
    if (!fs::is_directory(rel, ec)) return 0;
    const std::string want = "<setname>" + set + "</setname>";
    for (auto it = fs::recursive_directory_iterator(rel, fs::directory_options::skip_permission_denied, ec);
         it != fs::recursive_directory_iterator(); it.increment(ec)) {
        if (ec || !it->is_regular_file(ec) || it->path().extension() != ".mra") continue;
        std::ifstream in(it->path()); std::stringstream ss; ss << in.rdbuf(); const std::string t = ss.str();
        if (t.find(want) == std::string::npos) continue;
        const size_t r = t.find("<rotation>"); if (r == std::string::npos) return 0;
        const std::string v = t.substr(r + 10, t.find("</rotation>", r) - r - 10);
        return v.find("ccw") != std::string::npos ? 270 : v.find("cw") != std::string::npos ? 90 : 0;
    }
    return 0;
}

// the shared frame loop + WAV; only instantiated for cores with run_frames = true
template <class V, class C, class T> static void frame_loop(std::true_type, V *top, C &c, Opts &o, T &tick, int *port)
{
    std::vector<uint8_t> fb(C::W * C::H * 3);
    std::vector<int16_t> wav; long wav_acc = 0;
    int &x = c.ras_x, &y = c.ras_y, frame = 0, maxx = 0, maxy = 0, seq = o.seq;   // raster position lives in the Board
    bool &in_line = c.ras_in_line, vb_prev = true, m1_prev = false;
    std::map<int, int> pcs;
    const std::string stem = o.out + "/" + o.set + o.tag;
#ifdef MS_LIVE
    Live live; std::vector<int16_t> lsnd; long lacc = 0;
    if (o.live && !live.init("Verilator live: " + o.set, o.scale, o.rot < 0 ? 0 : o.rot, C::channels)) return;
#endif
    while (frame < o.frames && !c.stop) {
#ifdef MS_LIVE
        if (o.live && live.paused) { if (!live.poll()) break; live.show(fb, C::W, maxx, maxy, frame); SDL_Delay(16); continue; }
#endif
        c.before_clock(top, frame);
        tick();
        c.after_clock(top, frame);
        if (o.wav && (wav_acc += 48000) >= C::clk_hz) { wav_acc -= C::clk_hz; c.samples(top, wav); }
#ifdef MS_LIVE
        if (o.live && (lacc += 48000) >= C::clk_hz) { lacc -= C::clk_hz; c.samples(top, lsnd); }
#endif
        bool m1 = c.m1(top);
        if (m1 && !m1_prev) { int a = c.pc(top); pcs[a]++; if (seq > 0) { printf("%s%04X\n", c.seq_tag(top), a); seq--; } }
        m1_prev = m1;
        c.tick(top, frame);
        const bool cep = top->ce_pix;
        if (!C::frame_on_clock && !cep) continue;              // default: everything below happens on ce_pix only
        if (cep) c.pix(top, frame);
        if (top->video_vblank && !vb_prev) {                   // frame end
            frame++;
#ifdef MS_LIVE
            if (o.live) { live.show(fb, C::W, maxx, maxy, frame); live.audio(lsnd); if (!live.poll()) c.stop = true; }
#endif
            c.inputs(top, frame, port);
            c.in_ports(top, port);
            if (frame <= o.trace) c.trace_line(top, frame, pcs);
            pcs.clear();
            c.frame_end(top, frame);
            if (o.snap > 0 && frame % o.snap == 0) {
                char fn[1024]; snprintf(fn, sizeof fn, "%s_f%04d.ppm", stem.c_str(), frame);
                const int sw = C::snap_full ? C::W : maxx, sh = C::snap_full ? C::H : maxy;
                FILE *f = fopen(fn, "wb");
                if (f) {
                    fprintf(f, "P6\n%d %d\n255\n", sw, sh);
                    for (int r = 0; r < sh; r++) fwrite(&fb[r * C::W * 3], 1, sw * 3, f);
                    fclose(f);
                } else fprintf(stderr, "cannot write %s\n", fn);
                c.snap_line(top, frame, fn, maxx, maxy);
            }
            y = 0;
            if (C::line_reset) in_line = false;
        }
        vb_prev = top->video_vblank;
        if (!cep) continue;                                    // frame_on_clock: capture still on ce_pix only
        if (top->video_vblank) continue;
        if (top->video_hblank) { if (in_line) { y++; in_line = false; } x = 0; continue; }
        in_line = true;
        if (x < C::W && y < C::H) {
            uint8_t *p = &fb[(y * C::W + x) * 3]; p[0] = top->video_r; p[1] = top->video_g; p[2] = top->video_b;
            if (x + 1 > maxx) maxx = x + 1; if (y + 1 > maxy) maxy = y + 1;
        }
        x++;
    }
    c.finish(top);
    if (o.wav) write_wav(stem + ".wav", wav, C::channels, C::wav_count_frames);
    c.after_wav(top);
}
template <class V, class C, class T> static void frame_loop(std::false_type, V *, C &, Opts &, T &, int *) {}

// MiSTer order: reset held, index 0 downloaded, index 1 applied (post_load), reset released
template <class V, class C> static int run(int argc, char **argv, const char *default_set, C &c)
{
    Verilated::commandArgs(argc, argv);
    Opts o; o.set = default_set;
    c.argc = argc; c.argv = argv;
    c.defaults(o); parse(o, argc, argv); c.work = work_dir(o.root); c.opts(o); c.o = &o;
#ifndef MS_LIVE
    if (o.live) { fprintf(stderr, "--live needs the live build: make live, then obj_live/V<top> --live --set=%s\n", o.set.c_str()); return 1; }
#endif
    if (o.live && !o.frames_set) o.frames = INT_MAX;       // live: run until the window closes
    if (o.live && !o.snap_set) o.snap = 0;                 // live: no snapshots unless asked
    if (o.live && o.rot < 0) o.rot = mra_rot(o.root, o.set);   // live: rotation from the set's MRA unless given
    const char *env = getenv("MS_ROMS");
    c.roms = (env && *env) ? std::string(env) : c.work + "/roms";
    make_dirs(o.out);
    const int cfg_min = C::cfg_min >= 0 ? C::cfg_min : C::map_at + C::ports * 8;
    Bytes img; bool stale = false;
    for (int attempt = 0; attempt < 2; attempt++) {
        img = c.image(); c.dip = c.rom(".dip.bin"); c.cfg = c.rom(".idx1.bin");
        bool have = (!img.empty() || !C::needs_image) && (int)c.dip.size() >= C::ports && (int)c.cfg.size() >= cfg_min;
        if (have && C::rebuild_stale && attempt == 0) {        // bundle older than the scripts that build it => rebuild
            std::string bp = c.roms + "/" + o.set + ".idx1.bin";
            if (mtime(bp) < 0) bp = c.roms + "/" + o.set + ".idx0.bin";
            long b = mtime(bp), s = std::max(std::max(mtime(o.root + "/build_rom.py"), mtime(o.root + "/common/mra_image.py")),
                                             mtime(o.root + "/../tools/gen_mra.py"));
            if (b >= 0 && s > b && mtime(o.root + "/build_rom.py") >= 0) {
                fprintf(stderr, "ROM bundle for %s is older than its build scripts - rebuilding\n", o.set.c_str());
                have = false; stale = true;
            }
        }
        if (have) break;
        if (attempt) { fprintf(stderr, "missing %s/%s.* (build_rom.py failed?)\n", c.roms.c_str(), o.set.c_str()); return 1; }
        std::string cmd = "python3 -B '" + o.root + "/build_rom.py' '" + o.set + "'";
        if (!stale) fprintf(stderr, "no ROM bundle for %s - building: %s\n", o.set.c_str(), cmd.c_str());
        if (system(cmd.c_str()) != 0) {
            if (stale) { fprintf(stderr, "rebuild failed - using the existing (older) bundle for %s\n", o.set.c_str()); img = c.image(); c.dip = c.rom(".dip.bin"); c.cfg = c.rom(".idx1.bin"); break; }
            fprintf(stderr, "build_rom.py failed for %s\n", o.set.c_str()); return 1;
        }
    }

    V *top = new V;
    auto tick = [&] { top->clk = 0; top->eval(); top->clk = 1; top->eval(); };
    c.tick_clk = tick;
    int port[C::ports];
    for (int p = 0; p < C::ports; p++) port[p] = c.dip[p];
    top->reset = 1; top->crt_flip = o.flip;
    c.pre_load(top, c.cfg); c.in_ports(top, port);
    if (C::builtin_load) {
        for (int i = 0; i < 64; i++) tick();
        for (auto &d : c.downloads(img)) {
            c.set_index(top, d.first);
            for (size_t a = 0; a < d.second.size(); a++) {
                top->ioctl_addr = a; top->ioctl_dout = d.second[a]; top->ioctl_wr0 = 1; tick();
                top->ioctl_wr0 = 0; tick(); tick(); tick();
            }
            c.after_index(top, d.first, d.second.size());
        }
        c.post_load(top, c.cfg);
        for (int i = 0; i < C::settle; i++) tick();
        c.pre_release(top);
        top->reset = 0;
    }
    c.start(top);

    frame_loop(std::integral_constant<bool, C::run_frames>(), top, c, o, tick, port);
    delete top; return 0;
}

} // namespace ms
