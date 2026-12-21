#!/usr/bin/env python3
"""Generate MRAs for the NintendoPC core straight from MAME source. Engine: RodimusCoresMaster_MiSTer/tools/mra_lib.py
(its docstring has the release layout, the ioctl index map and the game-ID block).

Usage:
    gen_mra.py <releases_dir> [set ...]      (no sets: every supported set)
    gen_mra.py --check                       every GAME() in DRIVERS accounted for, every ROM_START parsed

Driver: nintendo/playch10.cpp (PlayChoice-10).

ROM store (index 0): every set's regions packed back to back from 0 (largest first, 256-byte aligned), one store sized
to the largest set. Each region's base / length is in the game-ID block's core bytes (CFG_AT = 64 with 6 port slots):
ROLES order, 6 bytes per role = base (3 bytes LE) + length (3 bytes LE); an absent role = base FFFFFF, length 0.
Region names are folded into roles first (pre_place): "maincpu" = the BIOS Z80 code ($0000-$3FFF) + the cart INST ROM
($C000-), "gfx1" = the BIOS menu characters, "gfx2" = the cart CHR.

Palette PROM, the BIOS (Z80 code, menu characters, colour PROMs) and the RP5H01 PROM are placed for every set
(checked 2026-12-19: 57 PC-10 sets with pal, z80, bioschr, proms, rp5h01).
"""
import re
import sys
from pathlib import Path
sys.path.insert(0, "/Work/Projects/RodimusCoresMaster_MiSTer/tools")
import mra_lib

# board variants (game-ID byte 0); 0 = the template test card until the PC-10 board lands
V_PC10 = 1

# PC-10 cart work RAM at $6000-$7FFF (flags2 bit 3); flags2 bit 4 = board NVRAM set (Core.NVRAM)
PC10_WRAM = {"playch10_d2", "playch10_e", "playch10_f2", "playch10_g", "playch10_k"}

PC10_MACHINES = ("playch10", "playch10_a", "playch10_b", "playch10_c", "playch10_d", "playch10_d2", "playch10_e",
                 "playch10_f", "playch10_f2", "playch10_g", "playch10_h", "playch10_i", "playch10_k")
# Controls (owner layout 2026-12-20): the MRA keeps MAME's input types / ids (Channel Select / Enter / Reset are three
# IPT_SERVICE bits, id 22); the top level wires the pads (Arcade-NintendoPC.sv ctl36 / pc10_keys) and names= below
# describe the pad slots after that wire. Slot 1 = A (gun sets: the trigger, A or the left mouse button).
BUTTON_NAMES = "A,B,Game Select,Start,Coin,Channel Select,Enter,Pause,-,-,-,Service"
BUTTON_NAMES_GUN = "Trigger" + BUTTON_NAMES[1:]
BUTTON_DEFAULT = "A,B,X,Y,R,Select,Start,L"

# Every MRA is a cabinet of 1-10 carts (slots). Index 0:
#   biosz  0x40000  48K  BIOS Z80 code, 3 variants (on chip; the core's store keeps 0xC000-0xDFFF as the INST buffer)
#   bchr   0x50000  32K  menu characters (one copy, on chip)
#   ddr    0x60000       colour PROMs (+0) + PPU palette (+0x300), captured by the dispatcher; carts from 0x61000:
#                        each slot's PRG, CHR, INST ROM and RP5H01 PROM, packed largest first
# ddr_rom mirrors every index-0 byte into DDR3. When the BIOS selects a slot (CSEL) the core copies its INST ROM into
# the INST buffer (the Z80 waits only if it touches INST / the RP5H01 port meanwhile), its RP5H01 bytes into the chip
# and its PRG into the 256K on-chip store (the cart CPU is held meanwhile); CHR is read from DDR3 through the cache.
# Game-ID core bytes (CFG_AT 64): 4 common roles x (base 3, length 3) | n_carts | mode | default slot map (10) |
#   n_carts x 20-byte cart entries: cart (core byte), flags (bit 0 = cart WRAM $6000), prg base/len, chr base/len,
#   inst base, rp5h01 base. mode 0: slot k holds cart k (k < n_carts); mode 1 (Players' Choice): the slot map (cart
#   number + 1 per slot, 0 = empty) comes from the OSD / the save file, the default map from here.
COMMON_ROLES = ["z80", "bioschr", "proms", "pal"]
CART_ROLES = ["prg", "chr", "inst", "rp5h01"]
ROLES = COMMON_ROLES + CART_ROLES
SLOTS, SLOT_BYTES, MAX_CARTS = 10, 20, 64
BIOSZ_BASE, BIOSZ_SIZE = 0x40000, 0xC000
BCHR_BASE, BCHR_SIZE = 0x50000, 0x8000
DDR_BASE, DDR_SIZE = 0x60000, 0x1000000
DDR_FIXED = {"proms": 0x0, "pal": 0x300}               # offsets inside ddr
CART_BASE = 0x61000                                     # first slot's carts data (index-0 address)
# Players' Choice: every cart in one MRA (alphabetical); the OSD "Players' Choice" page fills the 10 slots (Slot +
# Game: the core keeps the slot map and saves it through index 4, PC_SAVE_SIZE bytes, map at 0-9). OSD titles: the
# display name, or this short form where the OSD line is too narrow (the top level's CONF_STR carries the list, in
# this order: --check compares them).
PC_CHOICE_SETNAME, PC_CHOICE_TITLE, PC_SAVE_SIZE = "pc10choice", "PlayChoice-10", 8192
PC_SINGLES = "_PlayChoice-10 Games"                     # folder of the one-game MRAs (+ their _alternatives)
PC_SHORT = {"pc_bstar": "Baseball Stars", "pc_rrngr": "Chip'n Dale", "pc_miket": "Punch-Out!!",
            "pc_ngai2": "Ninja Gaiden II", "pc_ngai3": "Ninja Gaiden III", "pc_tmnt": "TMNT", "pc_tmnt2": "TMNT II",
            "pc_ftqst": "Uncle Fester's Quest"}
PC_CHOICE_DEFAULT = ["pc_smb", "pc_smb3", "pc_duckh", "pc_miket", "pc_mtoid", "pc_cntra", "pc_mman3", "pc_ngaid",
                     "pc_tmnt", "pc_drmro"]
STORE_OF_ROLE = {"z80": "biosz", "bioschr": "bchr"}
# PC-10 BIOS variants kept (owner 2026-12-18: Game Options "PC-10 BIOS" = Dual (default) / Single / Singleb; MAME's
# broken "alt" / "dualb" dropped). BIOS code: variant i at i x 0x4000 in role z80 (the board adds bios_sel x 0x4000).
# Characters: the three kept variants load the same three ROMs (CRC-checked in pre_place), so one copy (dual's).
PC10_BIOS = ("dual", "single", "singleb")
BIOS_Z80_STRIDE = 0x4000


class Core(mra_lib.Core):
    RBF = "NintendoPC"
    DRIVERS = ["playch10.cpp"]
    MACRO_HEADERS = []
    CLK_HZ, FRAME_HZ = 42_954_545, 21_477_272 / 4 / (341 * 262)   # rtl/pll outclk_0 = 2 x the 21.47727 MHz master crystal; PPU frame
    ARTWORK = False                 # no artwork module on this core (owner 2026-12-19: M10K for the PC-10 BIOS side)
    REGIONS = {"biosz": (BIOSZ_BASE, BIOSZ_SIZE), "bchr": (BCHR_BASE, BCHR_SIZE), "ddr": (DDR_BASE, DDR_SIZE)}
    ROM_PARALLEL = {"biosz": "PC-10 BIOS Z80 code: the BIOS Z80 reads it in the same clock as the cart 2A03 reads its "
                             "PRG (the core's 256K PRG store, filled from DDR3 per slot)",
                    "bchr": "PC-10 menu characters: the menu video reads them in the same clock as the Z80 (biosz) "
                            "and the 2A03"}
    ROM_OFFCHIP = {"ddr": "carts (PRG / INST / RP5H01 copied on chip per slot, CHR through the PPU cache), colour PROMs "
                          "and palette (captured)"}
    IGNORED_REGIONS = set()
    SUPPORTED = {
        **{(m, i): V_PC10 for m, i in [
            ("playch10", "init_playch10"), ("playch10", "init_pc_hrz"), ("playch10", "init_pc_gun"),
            ("playch10_a", "init_pcaboard"), ("playch10_b", "init_pcbboard"), ("playch10_c", "init_pccboard"),
            ("playch10_d", "init_pcdboard"), ("playch10_d2", "init_pcdboard"), ("playch10_e", "init_pceboard"),
            ("playch10_f", "init_pcfboard"), ("playch10_f2", "init_pcfboard"), ("playch10_g", "init_pcgboard"),
            ("playch10_g", "init_pcgboard_type2"), ("playch10_h", "init_pchboard"), ("playch10_i", "init_pciboard"),
            ("playch10_k", "init_pckboard")]},
    }
    # core byte (game-ID byte 2) = cartridge board
    DECODE = {"init_playch10": (0, 0), "init_pc_hrz": (1, 0), "init_pc_gun": (2, 0), "init_pcaboard": (3, 0),
              "init_pcbboard": (4, 0), "init_pccboard": (5, 0), "init_pcdboard": (6, 0), "init_pceboard": (7, 0),
              "init_pcfboard": (8, 0), "init_pcgboard": (9, 0), "init_pcgboard_type2": (10, 0),
              "init_pchboard": (11, 0), "init_pciboard": (12, 0), "init_pckboard": (13, 0)}
    SKIP = {}
    SKIP["playch10"] = "MACHINE_IS_BIOS_ROOT: the PC-10 BIOS on its own, no game (every pc_* set carries it)"
    # board NVRAM (MAME nvram device; fleet rule: NVRAM sets save it, no hiscore): the E board's cart WRAM. The other
    # boards have none.
    NVRAM = {"playch10_e": 8192}
    HISCORE_INIT_FRAME = {}
    HISCORE_CPUS = ("@:maincpu", "@:cart")
    # hiscore.dat entries outside CPU program space (PPU nametable RAM "@:ppu,videoram"): no hiscore until the hiscore
    # pass reaches that space (CIRAM is a RAM-pool block)
    HISCORE_SKIP = {"pc_1942", "pc_bfght", "pc_duckh", "pc_golf", "pc_goons", "pc_grdue", "pc_grdus",
                    "pc_hgaly", "pc_trjan"}
    BIOS_KEEP = PC10_BIOS
    # G3: the BIOS root is not the games' parent: every pc_* set is its own parent (own MRA, own series / category)
    BIOS_ROOT_AS_PARENT = True
    PORTS = [("BIOS",), ("P1",), ("P2",), ("SW1",), ("SW2",), ("TRIGGER",)]   # in_ports bytes 0-5

    def __init__(self):
        super().__init__()
        self._layout = {}

    def port_fixup(self, g, ports):
        if g["machine"].startswith("playch10"):
            # MAME's SW2 "Timer speed" field is mask 0xBF (bits I-N plus P, the driver's own note says it cannot be
            # expressed): the same switch bits as two fields, timer speed = bits 0-5, Free Play = bit 7 (switch P)
            sw2 = []
            for f in ports.get("SW2", []):
                if f["kind"] == "dip" and f["mask"] == 0xBF:
                    sw2.append(dict(f, mask=0x3F, default=f["default"] & 0x3F,
                                    settings=[(v, n) for v, n in f["settings"] if not v & 0x80]))
                    sw2.append(dict(f, mask=0x80, default=f["default"] & 0x80, name="Free Play",
                                    settings=[(0x00, "Off"), (0x80, "On")]))
                else:
                    sw2.append(f)
            if "SW2" in ports:
                ports["SW2"] = sw2
        return ports

    def mra(self, g, games, with_art=False):
        text = super().mra(g, games, with_art)
        m = re.findall(r'<buttons names="[^"]*" default="[^"]*"/>', text)
        assert len(m) == 1, g["name"]
        names = BUTTON_NAMES_GUN if g["init"] == "init_pc_gun" else BUTTON_NAMES
        return text.replace(m[0], f'<buttons names="{names}" default="{BUTTON_DEFAULT}"/>')

    def out_path(self, root, g, games):
        # one-game MRAs live in PC_SINGLES (their clones in PC_SINGLES/_alternatives); file / folder names carry
        # " (PlayChoice-10)" (as DECO's "(DECO)"): MiSTer names the save / hiscore files after the MRA, so they never
        # clash with the same game on another system's core; <name> stays the plain title.
        def tag(n):
            return n if "PlayChoice-10" in n else f"{n} (PlayChoice-10)"
        p = super().out_path(root, g, games)
        if p.parent.name.startswith("_") and p.parent.parent.name == "_alternatives":
            return root / PC_SINGLES / "_alternatives" / tag(p.parent.name) / f"{tag(p.stem)}.mra"
        return root / PC_SINGLES / f"{tag(p.stem)}.mra"

    def flags2(self, g):
        # bit 4: the set saves board NVRAM through index 4 (the core loads / saves it instead of hiscore); one-slot only
        return 0x10 if g["machine"] in self.NVRAM else 0

    def role(self, g, s):
        r, d = s["region"], s["dst"]
        if "#" in r:                                    # PC-10 BIOS variant (BIOS_KEEP): fixed stride inside its role
            r, b = r.split("#")
            i = self.BIOS_KEEP.index(b)
            if r == "maincpu":
                return "z80", d + i * BIOS_Z80_STRIDE
            if r == "gfx1":
                return "bioschr", d                     # one copy: pre_place drops the other variants' (same CRCs)
            raise SystemExit(f'{g["name"]}: BIOS region {r}#{b} has no role in tools/gen_mra.py')
        if r == "maincpu":
            return ("inst", d - 0xC000) if d >= 0xC000 else ("z80", d)
        if r == "gfx1":
            return "bioschr", d
        if r == "gfx2":
            return "chr", d
        named = {"prg": "prg", "proms": "proms", "ppu:palette": "pal", "rp5h01": "rp5h01"}
        if r not in named:
            raise SystemExit(f'{g["name"]}: region {r} has no role in tools/gen_mra.py')
        return named[r], d

    def pre_place(self, segs, g, variant):
        out, ext = [], {}
        dual_chr = {s["dst"]: s["crc"] for s in segs if s["region"] == "gfx1#dual"}
        for s in segs:
            if s["region"] in self.IGNORED_REGIONS:
                continue
            if s["region"].startswith("gfx1#") and s["region"] != "gfx1#dual":
                if dual_chr.get(s["dst"]) != s["crc"]:
                    raise SystemExit(f'{g["name"]}: {s["region"]} {s["name"]} differs from the dual BIOS characters')
                continue
            ro, d = self.role(g, s)
            if d < 0:
                raise SystemExit(f'{g["name"]}: {s["name"]} below its role {ro}')
            ext[ro] = max(ext.get(ro, 0), d + s["len"])
            out.append((ro, d, s))
        if ext.get("inst", 0) > 0x2000 or ext.get("rp5h01", 0) > 0x10 or ext.get("prg", 0) > 0x40000:
            raise SystemExit(f'{g["name"]}: INST / RP5H01 / PRG larger than the core\'s on-chip copies: {ext}')
        base = {}                                       # role -> index-0 address
        for ro in ("z80", "bioschr"):
            if ro in ext:
                st = STORE_OF_ROLE[ro]
                base[ro] = self.REGIONS[st][0]
        for ro, o in DDR_FIXED.items():
            if ro in ext:
                base[ro] = DDR_BASE + o
        pos = CART_BASE
        for ro in sorted((r for r in ext if r in CART_ROLES), key=lambda r: (-ext[r], ROLES.index(r))):
            base[ro] = pos
            pos = (pos + ext[ro] + 0xFF) & ~0xFF
        if pos > DDR_BASE + DDR_SIZE or ext.get("z80", 0) > BIOSZ_SIZE or ext.get("bioschr", 0) > BCHR_SIZE:
            raise SystemExit(f'{g["name"]}: does not fit the index-0 layout')
        self._layout[g["name"]] = (base, ext)
        reg = {"z80": "biosz", "bioschr": "bchr"}
        return [dict(s, role=ro, region=reg.get(ro, "ddr"),
                     dst=base[ro] + d - self.REGIONS[reg.get(ro, "ddr")][0], rsize=self.REGIONS[reg.get(ro, "ddr")][1])
                for ro, d, s in out]

    def slot_bytes(self, g, base, ext):
        """one slot of the game-ID slot table for set g (base: role -> index-0 address)"""
        def b3(v):
            return [v & 0xFF, v >> 8 & 0xFF, v >> 16 & 0xFF]
        out = [self.DECODE[g["init"]][0], 0x01 if g["machine"] in PC10_WRAM else 0x00]
        for ro in ("prg", "chr"):
            out += b3(base[ro]) + b3(ext[ro]) if ro in base else b3(0xFFFFFF) + b3(0)
        for ro in ("inst", "rp5h01"):
            out += b3(base.get(ro, 0xFFFFFF))
        assert len(out) == SLOT_BYTES
        return out

    def table(self, common_base, common_ext, carts, choice_map=None):
        """game-ID core bytes: common roles, cart count, mode, default slot map, cart entries (slot_bytes lists).
        choice_map = None: slot k = cart k; else Players' Choice with this default map (cart index per slot, None =
        empty)."""
        if not 1 <= len(carts) <= MAX_CARTS or (choice_map is None and len(carts) > SLOTS):
            raise SystemExit(f'{len(carts)} carts')
        tail = []
        for ro in COMMON_ROLES:
            b, n = (common_base[ro], common_ext[ro]) if ro in common_base else (0xFFFFFF, 0)
            tail += [b & 0xFF, b >> 8 & 0xFF, b >> 16 & 0xFF, n & 0xFF, n >> 8 & 0xFF, n >> 16 & 0xFF]
        m = choice_map or []
        tail += [len(carts), 0 if choice_map is None else 1] + \
                [(m[k] + 1 if k < len(m) and m[k] is not None else 0) for k in range(SLOTS)]
        for c in carts:
            tail += c
        return tail

    def index0(self, segs, g, variant):
        base, ext = self._layout[g["name"]]
        return segs, self.table(base, ext, [self.slot_bytes(g, base, ext)])

    # ------------------------------------------------------------ cabinets (several carts in one MRA)

    def cart_zips(self, g):
        return "|".join(dict.fromkeys([f'{g["name"]}.zip'] + ([f'{g["parent"]}.zip'] if g["parent"] else []) +
                                      ["playch10.zip"]))

    def cabinet(self, title, sets, games, choice_map=None):
        """index-0 segments (each with its zip list) and game-ID core bytes for a cabinet of carts `sets`"""
        if not 1 <= len(sets) <= (MAX_CARTS if choice_map is not None else SLOTS):
            raise SystemExit(f'{title}: {len(sets)} carts')
        segs, slots, pos = [], [], CART_BASE
        for k, name in enumerate(sets):
            g = games[name]
            st = self.setup(g)
            base, ext = self._layout[name]
            shift = pos - CART_BASE
            for x in st["seg0"]:
                if x["role"] in CART_ROLES:
                    segs.append(dict(x, addr=x["addr"] + shift, zip=self.cart_zips(g)))
                elif k == 0:
                    segs.append(dict(x, zip=self.cart_zips(g)))
            sbase = {ro: b + shift for ro, b in base.items() if ro in CART_ROLES}
            slots.append(self.slot_bytes(g, sbase, ext))
            end = max(b + ext[ro] for ro, b in sbase.items())
            pos = (end + 0xFFF) & ~0xFFF
            if k == 0:
                cbase = {ro: b for ro, b in base.items() if ro in COMMON_ROLES}
                cext = ext
        if pos > DDR_BASE + DDR_SIZE:
            raise SystemExit(f'{title}: {pos:#x} > the index-0 layout')
        return sorted(segs, key=lambda x: x["addr"]), self.table(cbase, cext, slots, choice_map)

    def cabinet_image(self, title, sets, games, choice_map=None):
        """(segments, game-ID block, idle bytes, lead set) of a cabinet; controls, DIPs and the game-ID header come from
        a gun cart if there is one (its TRIGGER port is mapped)"""
        segs, tail = self.cabinet(title, sets, games, choice_map)
        lead = next((games[n] for n in sets if games[n]["init"] == "init_pc_gun"), games[sets[0]])
        st = self.setup(lead)
        base_len = len(st["cfg"]) - len(self.table({}, {}, [self.slot_bytes(lead, *self._layout[lead["name"]])]))
        cfg = st["cfg"][:base_len] + tail
        # core byte: per slot; flags2 bit 4 (index-4 save): Players' Choice saves its slot map, other cabinets nothing
        cfg[2], cfg[3] = 0, (0x10 if choice_map is not None else 0)
        return segs, cfg, st["idle"], lead

    def cabinet_mra(self, setname, title, sets, games, choice_map=None):
        segs, cfg, _, lead = self.cabinet_image(title, sets, games, choice_map)
        text = self.mra(lead, games)

        def sub(pat, new):
            nonlocal text
            m = re.findall(pat, text, re.S)
            if len(m) != 1:
                raise SystemExit(f'{setname}: {pat} found {len(m)} times')
            text = text.replace(m[0], new)
        rows = "\n".join("            " + " ".join(f"{b:02X}" for b in cfg[i:i + 16]) for i in range(0, len(cfg), 16))
        sub(r'<rom index="1">.*?</rom>', f'<rom index="1">\n        <part>\n{rows}\n        </part>\n    </rom>')
        lines, at = [], 0
        for x in segs:
            if x["addr"] > at:
                lines.append(f'        <part repeat="0x{x["addr"] - at:X}">00</part>')
            lines.append(f'        <part zip="{x["zip"]}" crc="{x["crc"]}" name="{x["name"]}" offset="0x{x["src"]:X}" '
                         f'length="0x{x["len"]:X}"/>')
            at = x["addr"] + x["len"]
        sub(r'<!-- Index 0[^>]*-->\s*<rom index="0"[^>]*>.*?</rom>',
            f'<!-- Index 0: {len(sets)} carts ({", ".join(sets)}) -->\n    <rom index="0" md5="none" zip="playch10.zip">\n'
            + "\n".join(lines) + "\n    </rom>")
        text = re.sub(r'\n    <!-- Index 3[^>]*-->.*?(?=\n    <remark>)', '', text, flags=re.S)
        text = re.sub(r'\n    <nvram [^>]*/>', '', text)
        if choice_map is not None:                      # the slot map is saved through index 4 (the core's NVRAM path)
            text = text.replace('\n    <remark>', f'\n    <nvram index="4" size="{PC_SAVE_SIZE}"/>\n    <remark>', 1)
        sub(r'<name>[^<]*</name>', f'<name>{title}</name>')
        sub(r'<setname>[^<]*</setname>', f'<setname>{setname}</setname>')
        sub(r'<parent>[^<]*</parent>', f'<parent>{setname}</parent>')
        sub(r'<series>[^<]*</series>', '<series>PlayChoice-10</series>')
        sub(r'<category>[^<]*</category>', '<category>Compilation</category>')
        sub(r'<year>[^<]*</year>', '<year>1986</year>')
        sub(r'<manufacturer>[^<]*</manufacturer>', '<manufacturer>Nintendo</manufacturer>')
        sub(r'<buttons names="[^"]*"', f'<buttons names="{BUTTON_NAMES}"')
        sub(r'<remark>[^<]*</remark>', f'<remark>{title if "PlayChoice-10" in title else title + " (PlayChoice-10)"}: {", ".join(games[n]["desc"] for n in sets)}</remark>')
        return text

    CATEGORY_BY_PARENT = {
        **dict.fromkeys(['pc_1942', 'pc_cshwk', 'pc_cntra', 'pc_grdus', 'pc_suprc'], 'Shooter'),
        **dict.fromkeys(['pc_bfght', 'pc_sjetm', 'pc_ftqst'], 'Action'),
        **dict.fromkeys(['pc_bball', 'pc_bstar', 'pc_bload', 'pc_dbldr', 'pc_golf', 'pc_moglf', 'pc_miket', 'pc_wcup', 'pc_pwrst', 'pc_tbowl', 'pc_tenis', 'pc_tkfld', 'pc_vball'], 'Sports'),
        **dict.fromkeys(['pc_cvnia', 'pc_rrngr', 'pc_mario', 'pc_mman3', 'pc_mtoid', 'pc_ngaid', 'pc_ngai2', 'pc_ngai3', 'pc_pwbld', 'pc_rkats', 'pc_rnatk', 'pc_rygar', 'pc_smb', 'pc_smb2', 'pc_smb3', 'pc_tmnt', 'pc_goons', 'pc_ttoon', 'pc_ynoid'], 'Platform'),
        **dict.fromkeys(['pc_ddrgn', 'pc_kngfu', 'pc_tmnt2', 'pc_trjan'], "Beat 'em Up"),
        **dict.fromkeys(['pc_drmro'], 'Puzzle'),
        **dict.fromkeys(['pc_duckh', 'pc_hgaly', 'pc_wgnmn'], 'Light Gun'),
        **dict.fromkeys(['pc_ebike', 'pc_rcpam', 'pc_radrc', 'pc_radr2'], 'Racing'),
        **dict.fromkeys(['pc_gntlt'], 'Maze'),
        **dict.fromkeys(['pc_pinbt'], 'Pinball'),
    }

    # cabinets released as MRAs (setname: (title, carts)); TEST_CABINETS: sim only (verilator/build_rom.py), never shipped
    CABINETS = {}
    TEST_CABINETS = {"pc10t3": ("Test 3", ["pc_smb", "pc_duckh", "pc_tenis"])}

    def choice_carts(self, games):
        """Players' Choice: every parent cart, alphabetical (case-blind) by its OSD title -> [(set, OSD title)]"""
        par = [(PC_SHORT.get(n, mra_lib.display_name(g)), n) for n, g in games.items()
               if n not in self.SKIP and g["parent"] in (None, "playch10")]
        return [(n, t) for t, n in sorted(par, key=lambda x: x[0].lower())]

    def choice_conf(self, games):
        """the CONF_STR value list of the OSD "Game" option: Empty, then the carts in catalogue order"""
        return ",".join(["Empty"] + [t for _, t in self.choice_carts(games)])

    def write_cabinets(self, root, games, cabinets):
        for setname, (title, sets) in cabinets.items():
            path = root / f"{mra_lib.safe(title, self.SAFE_QMARK)} (PlayChoice-10).mra"
            path.write_text(mra_lib.mra_tidy.tidy(self.cabinet_mra(setname, title, sets, games)))
            print(f"{setname:12} {path.relative_to(root)} ({len(sets)} carts)")

    def write_choice(self, root, games):
        carts = [n for n, _ in self.choice_carts(games)]
        dmap = [carts.index(n) for n in PC_CHOICE_DEFAULT]
        path = root / f"{mra_lib.safe(PC_CHOICE_TITLE, self.SAFE_QMARK)}.mra"
        path.write_text(mra_lib.mra_tidy.tidy(self.cabinet_mra(PC_CHOICE_SETNAME, PC_CHOICE_TITLE, carts, games, dmap)))
        print(f"{PC_CHOICE_SETNAME:12} {path.relative_to(root)} ({len(carts)} carts)")

    def check(self):
        rc = super().check()
        games = mra_lib.mark_title_clashes(self.games(), self.CLASH_SHORT)
        top = (Path(__file__).resolve().parent.parent / "Arcade-NintendoPC.sv").read_text()
        want = f'"H8P5O[61:56],Game,{self.choice_conf(games)};"'
        if want not in top:
            print(f"Players' Choice titles: the top level's CONF_STR must carry\n    {want}")
            rc = 1
        return rc

    def main(self, argv):
        super().main(argv)
        if len(argv) == 2:                              # a full release: the cabinets + Players' Choice as well
            games = mra_lib.mark_title_clashes(self.games(), self.CLASH_SHORT)
            self.write_cabinets(Path(argv[1]), games, self.CABINETS)
            self.write_choice(Path(argv[1]), games)


if __name__ == "__main__":
    Core().main(sys.argv)
