#!/bin/bash
# lint.sh <root> <out>: full hierarchy lint of the core tree at <root> (verilator; vendor sys/ errors are baseline)
# File list = files.qip (common/qip_src.py); dpram_dc: common/ram_sim.sv; pll / pll_cfg / sync_fix / altddio_out are
# stubs (common/lint_stubs.sv).
R=$(cd "$1" && pwd); H=$(cd "$(dirname "$0")" && pwd); ulimit -v 8000000
F=$(cd "$R" && python3 -B -I "$H/common/qip_src.py" . | tr ' ' '\n' | grep -v '^rtl/ram_rom/dpram_dc.sv$' | sed "s#^#$R/#")
verilator --lint-only -Wno-fatal -DMISTER_FB=1 --top-module emu -I$R -I$R/rtl -I$R/sys $F \
  $R/sys/arcade_video.v $R/sys/gamma_corr.sv $R/sys/hps_io.sv $R/sys/hq2x.sv $R/sys/scandoubler.v $R/sys/video_cleaner.sv \
  $R/sys/video_freak.sv $R/sys/video_freezer.sv $R/sys/video_mixer.sv \
  $H/common/lint_stubs.sv $H/common/ram_sim.sv > $2 2>&1
echo "rc=$?"
