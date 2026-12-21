# NintendoPC full-board Verilator harness - build rules in common/harness.mk (synced from VerilatorMaster_MiSTer)
#   make && ./obj/Vboard_tb --set=<set> --frames=300 --snap=60   ->  out/*.ppm
#   (a missing ROM bundle is built automatically by build_rom.py from ../games/mame/)
RTL   = ../rtl
QIP_SRC = 1
QIP_EXCLUDE = ../Arcade-NintendoPC.sv
SIM_SRC = board_tb.sv common/ram_sim.sv common/ddr_rom_sim.sv common/ddr_stall_sim.sv common/ddram_sim.sv $(RTL)/ram_rom/ddr_rom.sv $(RTL)/ram_rom/ddr_arb.sv
POOL_MODS = dpram_dc|t65sv[A-Za-z0-9_]*|rp2a03[a-z0-9_]*|rp2c0xsv[a-z0-9_]*|t80sv[A-Za-z0-9_]*|rp5h01[a-z0-9_]*
include common/harness.mk
lint:
	$(V) --lint-only -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED -Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-TIMESCALEMOD --top-module $(TOP) $(SRC)
.PHONY: lint
