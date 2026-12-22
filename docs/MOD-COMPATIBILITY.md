# Mod compatibility for NightCity Console

## NightCity Console 2.1.0 on Steam and GOG 2.5.1

| Mod | Version | Where to install | Gameplay checks |
| --- | --- | --- | --- |
| Equipment-EX | 1.3.3 | Optional Mods | Clothing and body rendering, wardrobe and outfit switching |
| Cyberware-EX | 1.7.2 Extended | Optional Mods | Extra slots and operating systems |
| Virtual Atelier | 1.6.0 with a store pack | Import VA, then Add Mod for the store | Browse stores and buy items |
| Immersive Third Person | 2.0.1 with Native Settings 1.97 | Add Mod | F10 and `thirdperson`, smooth camera movement, first-person aiming on draw and third-person return on holster |
| V’s Edgerunners Mansion | Apartment DLC 2.0 with Native Interactions Framework 1.1.5 | Add Mod | Sleep, get up and use the coffee machine |

The 2.5.1 gameplay checks also covered Iconic Weapon Creator, Player Stats and noclip.
Use **MODS** to configure ITP. **Mod Settings** is a separate menu.
Lua support covers the recognized packages and their supported features.
Windows DLLs and arbitrary CET scripts cannot be installed through this bridge.

See the [installation guide](MOD-INSTALLATION.md) and [2.1.0 release notes](RELEASE-2.1.0-PUBLIC.md).

## Earlier tests on Steam 2.5.0

These checks target Cyberpunk 2077 **2.5.0**, native Apple Silicon Steam.
They describe tested flows and exact versions, not every feature or combination.
The final signed 1.9.0 build passed player compatibility and save/relaunch checks
with the combination below. Limited HUD's F7 binding and minimap opacity also
persisted after relaunch. Testing was performed on macOS 27.

The isolated 2.0 native runtime also passed the existing mod checks during
its migration. The final signed 2.0 installer passed ITP's player-selected F10
binding, Console toggle, smooth camera and weapon transitions, plus flight and
Mansion sleeping/coffee. The camera binding and tested features also passed
relaunch. Earlier baseline results below retain their original scope; this
does not claim every mod feature was retested in the final installer.

### Lua mod support on 2.5.0

| Mod | Reviewed version | Player-confirmed checks | Complete installer coverage |
| --- | --- | --- | --- |
| Native Settings | 1.97 | Menu construction, controls, reopening, ordinary keybindings roundtrip, saved Vehicle Call Cost settings | Original package import and selected-profile launch; ITP key selection and persistence |
| Vehicle Call Cost | Retained original package | Enabled/disabled charging, exact configured price, vehicle arrival and save/relaunch | Original package import and module startup; gameplay checks are from the earlier native builds |
| V's Edgerunners Mansion | Apartment DLC 2.0 with Native Interactions Framework 1.1.5 | Purchase/ownership, elevator both ways, bed prompts, sleeping/getting up, coffee/tea and save/relaunch | Original package import, sleeping/coffee and relaunch |
| Immersive Third Person: Best Of Both Worlds V2 | 2.0.1 | Smooth horizontal/vertical camera, walking/sprinting/crouching, F1 toggle, automatic first person when drawing a weapon and third person after holstering, manual first person, Distance/Height and persistent settings-page availability | Original package import, player-selected F10 binding, Console toggle, smooth camera, weapon transitions and relaunch persistence |

These packages are downloaded separately. Original ITP Lua and REDscripts are
not rewritten. The native bridge supplies the engine operations used by that
version. Native Settings and Mansion/NIF preparation use version-specific
framework and asset adaptations; downloaded originals remain untouched.
New upstream releases must be reviewed before this importer accepts them.
A working third-person exploration camera is not a claim of third-person
combat aiming: use ITP's first-person weapon transition.

## Existing mod baseline

| Mod | Version | Player-confirmed checks | Installation |
| --- | --- | --- | --- |
| Virtual Atelier | 1.6.0 | Store rendering, search, purchase/equip and save/relaunch | Download separately, then Import VA |
| PUBLICNET, now A.G.I.S. | 1.2.1 | Store listing and purchases with the tested VA version | Download separately, then Add Mod |
| Equipment-EX | 1.2.9 | Extra clothing slots, named outfits, switching and save/relaunch | Optional Mods in the launcher |
| Cyberware-EX | 1.5.6, default preset | Second operating system, abilities and save/relaunch | Optional Mods in the launcher |
| Immersive Rippers | 2.6.2 | Cassius Ryder chair, cyberware menu, exit/repeat and save/relaunch | Download separately, then Add Mod |
| Limited HUD | 2.23.1 author source snapshot | Settings, minimap toggle/rebinding, opacity, weapon/scanner/vehicle HUD transitions and settings persistence after relaunch | Download separately, then Add Mod |

Virtual Atelier, store packs, Immersive Rippers and Limited HUD are not bundled.
Use their official pages:

- [Virtual Atelier](https://www.nexusmods.com/cyberpunk2077/mods/2987)
- [PUBLICNET / A.G.I.S.](https://www.nexusmods.com/cyberpunk2077/mods/10909)
- [Immersive Rippers](https://www.nexusmods.com/cyberpunk2077/mods/7064)
- [Limited HUD](https://www.nexusmods.com/cyberpunk2077/mods/2592)

The tested Limited HUD package uses the author's exact files from commit
`7bc5ac17ebdae21d2c9067604cc6581ccca34012`, corresponding to the 2.23.1 changes.
This does not claim the generated test ZIP is byte-identical to the Nexus ZIP.
Only its main package is in scope; optional HUD replacements need separate tests.

The bundled foundation on 2.5 includes native RED4ext, ArchiveXL, TweakXL,
scoped Codeware support, Input Loader, Mod Settings and the redscript compiler.
Input Loader and Mod Settings passed custom input, settings controls, rebinding,
VA Instant Buy and relaunch checks. Windows native plugins remain unsupported. Lua support is limited to the
reviewed packages above and their exercised APIs.

Codeware support remains scoped. Full world, entity, quest, weather and service
persistence features are not covered by the listed tests. Rippers acceptance
is specific to Cassius Ryder; it does not establish every clinic or scene.
Unknown versions, optional presets and extra mods can require new compatibility
work. The importer flags detectable missing requirements and conflicts, but
cannot determine every dependency or minimum version from arbitrary packages.

Follow the [installation guide](MOD-INSTALLATION.md), keep a separate manual save
and report the exact mod version and first failure when exporting diagnostics.
