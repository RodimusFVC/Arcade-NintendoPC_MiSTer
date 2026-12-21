<p align="center">
  <img src="Useful Information/NintendoPC.png" width="260">
</p>

<h1 align="center">NintendoPC FPGA Core</h1>

<p align="center">
  Arcade hardware implementation for MiSTer FPGA
</p>

---

## Overview

FPGA implementation of the **Nintendo PlayChoice-10 (1986)**: the arcade cabinet that holds up to ten NES cartridges.
Players buy play time with coins and switch between the games from the BIOS's channel menu, with instruction pages on
the top monitor. The core runs the BIOS (Z80) and the game side (RP2A03 CPU, RP2C03B PPU, cart mappers) on their own
clocks, as on the real board, and shows both monitors (or one, with the Single BIOS).

Two kinds of `.mra`:

- **PlayChoice-10**: every game in one cabinet. Pick the ten games for the ten slots from the OSD (Players' Choice
  page); the line-up is saved.
- **`_PlayChoice-10 Games`**: one cabinet per game (that game in slot 1).

This core targets MiSTer FPGA and aims for accurate gameplay behavior, video timing, and sound reproduction.

---

## Core Information

| Field        | Value |
|--------------|--------|
| Core Name    | NintendoPC |
| Developer    | Nintendo (and licensees) |
| Players      | 1–2 |

## Games

54 games, plus 2 other versions in `_alternatives`:

| Game | Year | Genre | MAME set | Other versions (`_alternatives`) |
|------|------|-------|----------|----------------------------------|
| 1942 | 1987 | Shooter | `pc_1942` | – |
| Balloon Fight | 1984 | Action | `pc_bfght` | – |
| Baseball | 1984 | Sports | `pc_bball` | – |
| Baseball Stars: Be A Champ! | 1989 | Sports | `pc_bstar` | – |
| Bases Loaded | 1990 | Sports | `pc_bload` | – |
| Captain Sky Hawk | 1989 | Shooter | `pc_cshwk` | – |
| Castlevania | 1987 | Platform | `pc_cvnia` | – |
| Chip'n Dale: Rescue Rangers | 1990 | Platform | `pc_rrngr` | – |
| Contra | 1988 | Shooter | `pc_cntra` | – |
| Double Dragon | 1988 | Beat 'em Up | `pc_ddrgn` | – |
| Double Dribble | 1987 | Sports | `pc_dbldr` | – |
| Dr. Mario | 1990 | Puzzle | `pc_drmro` | Virus (Dr. Mario Prototype, PlayChoice-10) |
| Duck Hunt | 1984 | Light Gun | `pc_duckh` | – |
| Excitebike | 1984 | Racing | `pc_ebike` | – |
| Gauntlet | 1985 | Maze | `pc_gntlt` | – |
| Golf | 1984 | Sports | `pc_golf` | – |
| Gradius | 1986 | Shooter | `pc_grdus` | Gradius (PlayChoice-10, Older) |
| Hogan's Alley | 1984 | Light Gun | `pc_hgaly` | – |
| Kung Fu | 1985 | Beat 'em Up | `pc_kngfu` | – |
| Mario Bros. | 1983 | Platform | `pc_mario` | – |
| Mario's Open Golf | 1991 | Sports | `pc_moglf` | – |
| Mega Man III | 1990 | Platform | `pc_mman3` | – |
| Metroid | 1986 | Platform | `pc_mtoid` | – |
| Mike Tyson's Punch-Out!! | 1987 | Sports | `pc_miket` | – |
| Ninja Gaiden | 1989 | Platform | `pc_ngaid` | – |
| Ninja Gaiden Episode II: The Dark Sword Of Chaos | 1990 | Platform | `pc_ngai2` | – |
| Ninja Gaiden Episode III: The Ancient Ship Of Doom | 1991 | Platform | `pc_ngai3` | – |
| Nintendo World Cup | 1990 | Sports | `pc_wcup` | – |
| PinBot | 1988 | Pinball | `pc_pinbt` | – |
| Power Blade | 1991 | Platform | `pc_pwbld` | – |
| Pro Wrestling | 1986 | Sports | `pc_pwrst` | – |
| R.C. Pro-Am | 1987 | Racing | `pc_rcpam` | – |
| Rad Racer | 1987 | Racing | `pc_radrc` | – |
| Rad Racer II | 1990 | Racing | `pc_radr2` | – |
| Rockin' Kats | 1991 | Platform | `pc_rkats` | – |
| Rush'n Attack | 1987 | Platform | `pc_rnatk` | – |
| Rygar | 1987 | Platform | `pc_rygar` | – |
| Solar Jetman | 1990 | Action | `pc_sjetm` | – |
| Super C | 1990 | Shooter | `pc_suprc` | – |
| Super Mario Bros. | 1985 | Platform | `pc_smb` | – |
| Super Mario Bros. 2 | 1988 | Platform | `pc_smb2` | – |
| Super Mario Bros. 3 | 1988 | Platform | `pc_smb3` | – |
| Tecmo Bowl | 1989 | Sports | `pc_tbowl` | – |
| Teenage Mutant Ninja Turtles | 1989 | Platform | `pc_tmnt` | – |
| Teenage Mutant Ninja Turtles II: The Arcade Game | 1990 | Beat 'em Up | `pc_tmnt2` | – |
| Tennis | 1983 | Sports | `pc_tenis` | – |
| The Goonies | 1986 | Platform | `pc_goons` | – |
| Tiny Toon Adventures | 1991 | Platform | `pc_ttoon` | – |
| Track & Field | 1987 | Sports | `pc_tkfld` | – |
| Trojan | 1986 | Beat 'em Up | `pc_trjan` | – |
| Uncle Fester's Quest: The Addams Family | 1989 | Action | `pc_ftqst` | – |
| Volley Ball | 1986 | Sports | `pc_vball` | – |
| Wild Gunman | 1984 | Light Gun | `pc_wgnmn` | – |
| Yo! Noid | 1990 | Platform | `pc_ynoid` | – |

---

## Controls

Default MiSTer gamepad mapping (both pads; the cabinet's panel buttons work from either pad):

| Games | D-Pad / Joystick | A | B | X | Y | Select | Start | Right Shoulder | Left Shoulder |
|-------|------------------|---|---|---|---|--------|-------|----------------|---------------|
| All games | Move (8-way) | A | B | Game Select | Start | Channel Select | Enter | Insert Coin | Pause |
| Duck Hunt, Hogan's Alley, Wild Gunman | Aim (also mouse / left stick) | Trigger (also left mouse button) | – | Game Select | Start | Channel Select | Enter | Insert Coin | Pause |

- **Select + Start held**: the cabinet's Reset key: back to the channel menu (remaining play time is kept).
- **Service** is unmapped; assign it in the MiSTer input menu if needed.

---

## Features

- Both monitors: the menu / instruction screen and the game screen, in eight layouts (stacked, side by side, single
  screen, or split between HDMI and a CRT)
- PC-10 BIOS choice in Game Options: Dual (two monitors), Single and Singleb (one monitor, switching between menu and game)
- PlayChoice-10 cabinet: any ten games in the ten slots, chosen in the OSD and saved automatically
- Light gun games with mouse, analog stick or D-pad aiming and an optional crosshair
- Battery-backed save for Mike Tyson's Punch-Out!!
- Flip Screen option: the whole picture turned 180° in the core (HDMI and analog)
- MiSTer-compatible .mra provided
- Verified ROM definitions with checksums

---

## ROM Requirements

ROM files are **not included**.

To use this arcade core, you must provide legally obtained ROM files.

To simplify setup:

- `.mra` files are provided in the **Releases** section.
- The `.mra` specifies all required ROM files along with checksums.
- The ROM `.zip` filename corresponds to the naming convention used by the MAME project. Every game also needs the
  PlayChoice-10 BIOS, `playch10.zip`.

For setup instructions and environment configuration, refer to:

MiSTer Arcade ROM guide:  
https://github.com/MiSTer-devel/Main_MiSTer/wiki/Arcade-Roms

---

## Installation

1. Copy the core `.rbf` file to your MiSTer `/_Arcade/cores` folder.
2. Copy `PlayChoice-10.mra` and the `_PlayChoice-10 Games` folder (with its `_alternatives` folder) to your MiSTer
   `/_Arcade` folder.
3. Place the appropriate ROM `.zip` files, and `playch10.zip`, in your `/games/mame` directory.
4. Launch the core from the MiSTer Arcade menu.

---

## Legal Notice

This project contains **no copyrighted game data**.

Users are responsible for obtaining and using ROM files in accordance with applicable laws.

Do not request ROM files in issues or discussions.

---

## Credits

FPGA core development: RodimusFVC  
Original arcade games © Nintendo and the original publishers
