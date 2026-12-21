# harness.mk - shared Verilator build rules for MiSTer full-board harnesses.
# MASTER COPY lives in VerilatorMaster_MiSTer/common/ - edit it there, then sync.sh it into each core.
# The core Makefile sets SRC (its RTL + sim models, common/*.sv|v included) - or QIP_SRC = 1 (below) - optionally TOP / DRIVER / OBJ /
# VFLAGS_EXTRA, OPT_FAST (C++ optimisation, default -O2) or a whole replacement VFLAGS, then does
# `include common/harness.mk`.
# Multi-board cores also set POOL_MODS (extended regex of the module names instanced in the dispatcher's pool
# sections, e.g. t80sv_T80pa|ay8910sv|m6800sv) and optionally POOL_DIR (default ../rtl/boards): common/pool_check.sh then
# runs before every build and fails it when a board instances a pooled module or a RAM primitive.
# QIPSRC-2026-10-29: QIP_SRC = 1 -> SRC = the .sv / .v files.qip compiles (common/qip_src.py; sys/ dropped), minus
# QIP_EXCLUDE_DEFAULT (top level, artwork, controllers, FPGA-only RAM / DDR) and the core's QIP_EXCLUDE (make
# patterns), plus the core's SIM_SRC (board_tb.sv, common/ram_sim.sv, sim models of VHDL chips, patched copies).
ifdef QIP_SRC
QIP_EXCLUDE_DEFAULT ?= ../Arcade-%.sv ../rtl/art/% ../rtl/mister_custom/controllers.sv ../rtl/ram_rom/dpram_dc.sv \
                       ../rtl/ram_rom/ddr_rom.sv ../rtl/ram_rom/ddr_arb.sv
SRC := $(filter-out $(QIP_EXCLUDE_DEFAULT) $(QIP_EXCLUDE),$(shell python3 -B -I common/qip_src.py ..)) $(SIM_SRC)
endif
V      ?= verilator
TOP    ?= board_tb
DRIVER ?= sim_board.cpp
OBJ    ?= obj
OPT_FAST ?= -O2
# mister_sim.h uses std::filesystem; Verilator 4.204 compiles gnu++14 unless told otherwise.
CXXSTD   ?= -std=gnu++17
VFLAGS   ?= -cc -O3 --x-assign fast --x-initial fast --noassert -Wno-fatal -Wno-lint -Wno-style \
            --converge-limit 6000 $(VFLAGS_EXTRA)

all: $(OBJ)/V$(TOP)
$(OBJ)/V$(TOP): $(SRC) $(DRIVER) common/mister_sim.h
	$(V) $(VFLAGS) -exe --Mdir $(OBJ) --top-module $(TOP) $(SRC) $(abspath $(DRIVER))
	rm -f $(OBJ)/V$(TOP)__ALL.a $(OBJ)/V$(TOP)__ALL.o    # STALEALL-2026-10-30: ar updates in place; a stale __ALL.o from a pre-split build would link the old model
	$(MAKE) -C $(OBJ) -f V$(TOP).mk -j8 OPT_FAST="$(OPT_FAST) $(CXXSTD)" >/dev/null
# LIVE-2026-10-29: `make live` = the same model with the live view (SDL2 window, keyboard, audio) in obj_live/;
# run: obj_live/V$(TOP) --live --set=<set> [--scale=N --rot=0|90|180|270]. Normal builds never link SDL.
OBJ_LIVE ?= obj_live
live: $(OBJ_LIVE)/V$(TOP)
$(OBJ_LIVE)/V$(TOP): $(SRC) $(DRIVER) common/mister_sim.h
	$(V) $(VFLAGS) -exe --Mdir $(OBJ_LIVE) --top-module $(TOP) -CFLAGS "-DMS_LIVE $(shell sdl2-config --cflags)" \
	    -LDFLAGS "$(shell sdl2-config --libs)" $(SRC) $(abspath $(DRIVER))
	rm -f $(OBJ_LIVE)/V$(TOP)__ALL.a $(OBJ_LIVE)/V$(TOP)__ALL.o
	$(MAKE) -C $(OBJ_LIVE) -f V$(TOP).mk -j8 OPT_FAST="$(OPT_FAST) $(CXXSTD)" >/dev/null
clean:                                  # build cache only; sim output lives in the work folder
	rm -rf $(OBJ) $(OBJ_LIVE)
.PHONY: all live clean

# POOLCHECK-2026-10-27: shared-pool guard, order-only (runs on every build, never forces a rebuild by itself)
ifdef POOL_MODS
POOL_DIR ?= ../rtl/boards
$(OBJ)/V$(TOP) $(OBJ_LIVE)/V$(TOP): | pool_check
pool_check:
	@bash common/pool_check.sh '$(POOL_DIR)' '$(POOL_MODS)'
.PHONY: pool_check
endif
