#!/usr/bin/env python3
"""Build the ioctl images an MRA would send, from MAME zips, using tools/gen_mra.py placement.
    build_rom.py <set> [<zip> ...] -> roms/<set>.idx0.bin, .idx1.bin, .dip.bin, .idx2.bin (SDRAM sets)   ($MS_ROMS overrides roms/)
    <set> may be a gen_mra CABINETS / TEST_CABINETS name: every cart's zips are merged.
    No zips given = <set>.zip + its parents from ../games/mame/. Zip->image is common/mra_image.py."""
import sys
from pathlib import Path
here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent / "tools"))
sys.path.insert(0, str(here / "common"))
import gen_mra as g
import mra_image as mi

core = g.Core()
games = core.parse_games()
name = sys.argv[1]
cabs = {**core.CABINETS, **core.TEST_CABINETS}
if name in cabs or name == g.PC_CHOICE_SETNAME:            # a cabinet of several carts (gen_mra CABINETS / TEST_CABINETS
    if name == g.PC_CHOICE_SETNAME:                        # / Players' Choice)
        sets = [n for n, _ in core.choice_carts(games)]
        title, dmap = g.PC_CHOICE_TITLE, [sets.index(n) for n in g.PC_CHOICE_DEFAULT]
    else:
        (title, sets), dmap = cabs[name], None
    segs, cfg, idle, _ = core.cabinet_image(title, sets, games, dmap)
    zips = sys.argv[2:] or list(dict.fromkeys(z for n in sets for z in mi.find_zips(n, games, here.parent / "games/mame")))
    img = mi.index0(segs, zips)
    mi.write(here, name, img, cfg, idle)
    print(f"{name}: {len(img):#x} bytes ({len(sets)} carts)")
    sys.exit(0)
s = core.setup(games[name])
zips = sys.argv[2:] or mi.find_zips(name, games, here.parent / "games/mame")
img = mi.index0(s["seg0"], zips)
mi.write(here, name, img, s["cfg"], s["idle"])
if 2 in s["placed"]:
    img2 = mi.index0(s["placed"][2], zips)
    (mi.rom_dir(here) / f"{name}.idx2.bin").write_bytes(bytes(img2))
    print(f"{name}: index 2 {len(img2):#x} bytes")
print(f"{name}: {len(img):#x} bytes, idle {' '.join('%02X' % b for b in s['idle'])}")
