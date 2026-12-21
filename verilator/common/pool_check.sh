#!/bin/bash
# pool_check.sh <boards_dir> <mods>  - the shared-pool guard (POOLCHECK-2026-10-27), run by harness.mk.
#
# A multi-board core runs ONE board at a time, so every CPU, sound chip, ROM store and board RAM lives ONCE in the
# dispatcher (rtl/<core>_dispatcher.sv: chip_pool_pkg / ram_pool_pkg buses, rom<n> ports), and boards drive those ports.
# This fails (rc 1, prints file:line) if any file under <boards_dir>
#   - instances one of <mods> (an extended regex of the module names in the dispatcher's pool sections, from the core
#     Makefile's POOL_MODS) or a RAM primitive (dpram_dc / dpram / spram / altsyncram, always checked), or
#   - declares a RAM-sized memory array for Quartus to infer (common/pool_arrays.py: >= 64 entries or >= 1 Kbit, or a
#     size it can't resolve).
# Exceptions are the OWNER's decision only. A line carrying "// POOL-EXCEPTION: <reason>" passes this build check, but
# the tag is valid only when the owner approved it in advance (entry "pool:<path>:<name>" in passaudit.py EXCEPTIONS;
# the gate fails every tag and array without one). Never add the tag yourself: stop and report.
# Skipped: board_template.sv and comment lines.
dir=${1:?usage: pool_check.sh <boards_dir> <mods>}
mods="${2:+$2|}dpram_dc|dpram|spram|altsyncram"
[ -d "$dir" ] || { echo "pool_check: no $dir"; exit 1; }
rc=0
hits=$(grep -rnE --include='*.sv' --include='*.v' \
         "^[[:space:]]*($mods)[[:space:]]*(#|\(|[A-Za-z_][A-Za-z0-9_]*[[:space:]]*(\(|$))" "$dir" \
       | grep -v '/board_template\.sv:' | grep -v 'POOL-EXCEPTION:')
if [ -n "$hits" ]; then
    echo "pool_check: boards must drive the dispatcher pools, not instance their own:"
    echo "$hits"
    rc=1
fi
python3 -B -I "$(dirname "$(readlink -f "$0")")/pool_arrays.py" "$dir" || rc=1
if [ $rc -ne 0 ]; then
    echo "pool_check: move it into the dispatcher's pool. Can't? STOP and report it to the owner with the numbers;"
    echo "            only the owner grants a POOL-EXCEPTION (never add the tag yourself)."
    exit 1
fi
echo "pool_check: OK ($dir)"
