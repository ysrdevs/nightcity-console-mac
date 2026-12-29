# NightCity runtime on Cyberpunk 2077 2.5.1 (Steam, native Mac)

Unofficial port of the native runtime shipped with **NightCity Console for Mac 2.0.3** (which supports game 2.5.0 only)
to game **2.5.1** (Steam build 5832355, executable UUID `2646BB61-7EAA-38DA-953B-95DEBEFAD5C4`).

It gives you RED4ext, ArchiveXL, TweakXL, Codeware, Input Loader and Mod Settings on 2.5.1, started by a script.
It does **not** make the NightCity Console app itself accept 2.5.1, and it leaves out the Console's in-game overlay
(`NightCityFrontend.dylib`, `NightCityRuntime`), which is pinned to the 2.5.0 image.

This folder contains no game files and no NightCity Console binaries. The installer takes the runtime from your own
copy of NightCity Console 2.0.3.

## Requirements

- Apple Silicon Mac, Cyberpunk 2077 2.5.1 from Steam (native Mac version)
- NightCity Console for Mac **2.0.3** in `/Applications` (it does not need to be "installed" into the game)
- Steam running when you start the game

## Install

```
./install.sh                          # game in Steam's default library
./install.sh "/path/to/Cyberpunk 2077"   # game somewhere else
```

Then start the game with `~/.nightcity251/play.sh`, or make Steam's Play button do it: Cyberpunk 2077 > Properties >
General > Launch Options: `/Users/<you>/.nightcity251/play.sh %command%` (the installer prints the exact line).

The main menu shows **Mods** and **Mod Settings** when it works. Install mods by hand into `r6/scripts`, `r6/tweaks`,
`r6/input`, `archive/Mac/mod` and `red4ext/plugins` (or with a mod's own installer).

`./uninstall.sh` removes what the installer added and leaves your other mods alone.

## What the installer does

1. Checks the game program's SHA-256 (2.5.1) and the Console's runtime files (2.0.3). On a mismatch it changes nothing.
2. Copies the runtime into the game folder (`red4ext/`, `engine/tools/`, `r6/scripts/zz_nightcity_plugins/`).
   No existing game file is replaced.
3. Installs `cyberpunk2077_addresses.json` ported to 2.5.1 (see below).
4. Patches the installed `ModSettings.dylib`: its `IsSupportedImage()` only accepts the 2.5.0 executable; it is made to
   return true (8 bytes at 0x3d110), and the dylib is re-signed ad hoc.
5. Copies `Cyberpunk2077.app` to `~/.nightcity251/` and re-signs the **copy** ad hoc with the entitlements the hooks need
   (`allow-jit`, `allow-unsigned-executable-memory`, `disable-executable-page-protection`, `disable-library-validation`,
   `allow-dyld-environment-variables`). The Steam-signed original has the hardened runtime and is killed with
   `CODESIGNING / Invalid Page` as soon as RED4ext patches a code page. The Steam install is not modified.
6. Sets `CFBundleShortVersionString` of the copy to `2.5.0`: RED4ext reads the game version from there, and Codeware and
   Mod Settings declare runtime 2.5.0.0 and are refused otherwise. For the same reason the address table keeps
   `"game_version": "2.5.0"` (with the 2.5.1 UUID), because RED4ext compares the two.

`play.sh` compiles `r6/scripts` with the Console's `scc` into `r6/cache/native20/final.redscripts` (the original
`final.redscripts` is not touched) and starts the signed copy with `DYLD_INSERT_LIBRARIES=red4ext/RED4ext.dylib`,
`DYLD_FORCE_FLAT_NAMESPACE=1`, `SteamAppId=1091500` and `-scriptsBlobPath=...`.

## The address table

The 2.0.3 table has 214 verified entries (204 code, 2 `__DATA_CONST`, 8 `__DATA`). 2.5.1 is heavily reordered: the
204 code entries moved by 90 different deltas.

`tools/port_addresses.py <2.5.0 exe> <2.5.1 exe> <2.5.0 addresses.json> <out.json>` matches each function by its
instruction bytes with PC-relative operands masked (B/BL, ADR/ADRP, literal loads, the imm12 after ADRP), growing the
window from 12 to 256 instructions until the match is unique, and resolves data entries by voting over ADRP+ADD/LDR
references from matched code. It resolved 202 of 214. (The 2.5.0 executable comes from Steam depot 2060314,
manifest 2945749324981887806.)

These 12 functions changed in 2.5.1 and were placed by hand from the disassembly (old -> new offset in `__TEXT`):

| hash | 2.5.0 | 2.5.1 | note |
|---|---|---|---|
| 3791200470 | 0x1098FC0 | 0x33C4FBC | larger stack frame |
| 404169501 | 0x1099FBC | 0x33C60FC | larger stack frame, registers reassigned |
| 1185093671 | 0x12090B0 | 0x352E654 | new call at function start |
| 1285325497 (`ResourceSerializer_ExecuteFinalizationJob_Mac25`) | 0x12092E0 | 0x352E888 | smaller frame |
| 39206067 | 0x17D3158 | 0x49E4970 | larger frame |
| 2855474741 | 0x18A5174 | 0x4AAE484 | new call at function start |
| 2954893634 | 0x23B3438 | 0x2D36924 | constant 0x6AF bound became a field read |
| 3123320294 | 0x23B34B4 | 0x2D369A4 | same |
| 1444748215 | 0x23B3CB0 | 0x2D371A4 | same |
| 3766105236 | 0x4BBF438 | 0x2551FD0 | one of several near-identical functions; chosen by position |
| 3273923080 | 0x4D7EFB8 | 0x223596C | larger frame |
| 3729789488 | 0x4D7FBA8 | 0x2236538 | vtable slot 0x100 -> 0xF8 |

All six plugins pass `red4ext_plugin_check` against the ported table.

## Tested

On one machine (macOS 27, Apple Silicon): the game boots, RED4ext attaches its hooks, ArchiveXL, Codeware, Mod Settings,
TweakXL and Input Loader load, a save loads and plays, and Immersive Third Person 2.0.1 (via
[cp2077-itp-mac](https://github.com/prex-xo/cp2077-itp-mac), including its ITPMac plugin) works.

Not tested: long play sessions, most mods, the Console's Lua mods and overlay (not installed by this patch).
The plugins were built against 2.5.0 structures; anything that changed layout in 2.5.1 can still misbehave.
A game update breaks this until the table is ported again.
