# NightCity Console for Mac 2.1.0

**Release candidate for Cyberpunk 2077 2.5.1 (5832355) on Apple Silicon.** Final in-game checks are pending on both stores.

## What changed

- Steam and GOG have separate native runtimes. The launcher checks the selected game and uses its matching files.
- **F1 → Player Stats** shows current values and lets you apply and reset Console stat changes. For example, set a carry capacity bonus and use **Reset** on that row to remove it.
- **Optional Mods** offers Equipment-EX 1.3.3 and Cyberware-EX 1.7.2 Extended. Extended adds slots across several cyberware areas. The mod’s normal unlock requirements still apply.
- The 2.5.1 runtime includes updated clothing and appearance handling and the Lua interfaces used by Mansion and Immersive Third Person. Install these mods and their dependencies separately. Only recognized packages are accepted.

## Installing or updating

1. Keep a separate manual save and quit the game and launcher.
2. Copy NightCity Console to Applications. Open it and select the folder containing the correct edition of `Cyberpunk2077.app`.
3. Click **Install** or **Reinstall NightCity Console**. Wait for preparation to finish before using **Play**. Repeat in the other game folder if you have both editions.
4. Check **Optional Mods** for existing installations before adding a package. Use **Add Mod** for supported third-party downloads. Virtual Atelier also needs a store pack.

For Steam 2.5.0, keep NightCity Console 2.0.3. Windows DLLs and arbitrary CET scripts are unsupported. If a launch fails, use **Export Diagnostics** and include the game edition and the first error message.
