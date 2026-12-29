# NightCity Console for Mac 2.1.1

This hotfix targets two crashes reported on **Cyberpunk 2077 2.5.1**. One download covers **Steam and GOG** on Apple Silicon Macs.

## Updating from 2.1.0

1. Quit Cyberpunk 2077 and NightCity Console.
2. Open the DMG or extract the ZIP. Replace NightCity Console in Applications.
3. Open the new app and check that the selected game folder contains `Cyberpunk2077.app`.
4. Click **Reinstall NightCity Console**, then **Play**. If you use both editions, repeat this step for the other game folder.

**Replacing the app alone leaves the old runtime in your game folder.** There is no need to uninstall first, remove mods or delete compiler files.

## What changed

- **ArchiveXL checks clothing meshes** before the game uses them. If a mesh fails to load or has the wrong type, ArchiveXL skips it and keeps the remaining outfit parts in order. The affected piece may be missing.
- **Codeware no longer declares an unused stat listener.** This change targets a separate crash when the game reloads scripts.
- **The launcher recognizes original 2.1.0 files** even when their installation records are missing. It preserves edited files and reports conflicts.

## Verification

Offline upgrades from 2.1.0 passed on both Steam and GOG, including interrupted installs, missing installation records and fresh script compilation with mods installed. The two original player crashes still need confirmation on the affected Macs.

Apple notarized the app and DMG. The ZIP contains the same stapled app. Download either package. `SHA256SUMS` lists both.

If the game still crashes, use **Export Diagnostics** after the crash and include your storefront and the last action you took. For a freeze, export while the game is still running.
