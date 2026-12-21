"""mra_image.py - shared half of build_rom.py: MAME zips -> the ioctl images an MRA would send.
MASTER COPY lives in VerilatorMaster_MiSTer/common/ - edit it there, then sync.sh it into each core.
The core's build_rom.py keeps its own gen_mra.py calls and .idx1.bin layout (input map at byte 16).
NO ROM DATA EVER LIVES IN THE MASTER OR THE CORE TREE. Images go to $MS_ROMS if set, else the core's work folder
<folder holding the core>/verilator_local_files/<core>/roms/ ($MS_WORK replaces .../verilator_local_files)."""
import os
import zipfile
from pathlib import Path


def work_dir(here):
    """<folder holding the core>/verilator_local_files/<core folder name> - outside every repo"""
    core = Path(here).resolve().parent
    base = Path(os.environ["MS_WORK"]) if os.environ.get("MS_WORK") else core.parent / "verilator_local_files"
    return base / core.name


def rom_dir(here):
    """where the ROM bundle lives: $MS_ROMS, else <work>/roms (never inside the core tree)"""
    return Path(os.environ["MS_ROMS"]) if os.environ.get("MS_ROMS") else work_dir(here) / "roms"


def out_dir(here):
    """where the sim writes frames / WAVs: $MS_OUT, else <work>/out (never inside the core tree)"""
    return Path(os.environ["MS_OUT"]) if os.environ.get("MS_OUT") else work_dir(here) / "out"


def find_zips(name, games, zip_dir, extra=()):
    """<set>.zip plus its parent chain from the core's games/mame/ - what MiSTer's MRA would merge;
    extra = further zip names the MRA also merges (e.g. a board-level zip holding a shared PROM)"""
    zips, n = [], name
    while n:
        z = Path(zip_dir) / f"{n}.zip"
        if z.exists():
            zips.append(str(z))
        n = games[n].get("parent") if n in games else None
    zips += [str(Path(zip_dir) / z) for z in extra if (Path(zip_dir) / z).exists()]
    if not zips:
        raise SystemExit(f"no zip for {name} in {zip_dir}")
    return zips


def index0(segs, zip_paths):
    """gen_mra place() segments for index 0 (addr/len/crc/src, or fill, or ilv) -> bytearray; first zip wins on a CRC"""
    segs = sorted(segs, key=lambda s: s["addr"])
    by_crc = {}
    for z in [zipfile.ZipFile(p) for p in zip_paths]:
        for i in z.infolist():
            by_crc.setdefault("%08x" % i.CRC, (z, i.filename))
    img = bytearray(segs[-1]["addr"] + segs[-1]["len"])
    for s in segs:
        if s.get("data") is not None:                      # inline part (mra_lib extra_segments)
            img[s["addr"]:s["addr"] + s["len"]] = bytes(s["data"])
            continue
        if s.get("fill") is not None:
            img[s["addr"]:s["addr"] + s["len"]] = bytes([s["fill"]]) * s["len"]
            continue
        if s.get("ilv") is not None:                       # mra_lib INTERLEAVE: lane p of byte i at addr + n * i + p
            n = len(s["ilv"])
            for p, pcs in enumerate(s["ilv"]):
                lane = b"".join(by_crc[x["crc"]][0].read(by_crc[x["crc"]][1])[x["src"]:x["src"] + x["len"]] for x in pcs)
                img[s["addr"] + p:s["addr"] + s["len"]:n] = lane
            continue
        z, fn = by_crc[s["crc"]]
        img[s["addr"]:s["addr"] + s["len"]] = z.read(fn)[s["src"]:s["src"] + s["len"]]
    return img


def write(here, name, idx0, idx1, dip):
    """<name>.idx0.bin / .idx1.bin / .dip.bin into rom_dir()"""
    d = rom_dir(here)
    d.mkdir(parents=True, exist_ok=True)
    (d / f"{name}.idx0.bin").write_bytes(bytes(idx0))
    (d / f"{name}.idx1.bin").write_bytes(bytes(idx1))
    (d / f"{name}.dip.bin").write_bytes(bytes(dip))
