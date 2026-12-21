# Local Console release assembly

This workflow builds NightCity Console's launcher and overlay from the public
source and combines them with explicit prebuilt dependencies. Use Apple Silicon,
Xcode command line tools and Python 3.10 or later. Network access is used for the
pinned overlay dependencies and release archives.

The current macOS RED4ext/SDK, TweakXL, ArchiveXL, Codeware, Input Loader and
Mod Settings adaptations are
maintained separately and are not included as implementation source here.
Separate repositories are planned. Assemble with the accepted native runtime
input below; this is not a public source-build recipe for those frameworks.

The public 1.5.0 app ZIP from release `v1.5.0-beta.2` is the 2.3.1 compatibility baseline. Its payload differs from
the source tag and from the current installed game. Release builds preserve its
loader, Frida Gadget, plugin libraries, address database and configuration.
They never import dependencies from the live game or overwrite developer `deps/`.

The archived baseline ZIP has SHA-256:

```
19f83a8546819cf09091bb836e585940eaed23a87447009184249d5d2f031151
```

For 2.1.0, supply both prepared 2.5.1 storefront payloads and the pinned EX inputs in addition to the
compatibility dependencies. The public checkout assembles these binaries; it
does not build the private native runtime or framework ports.

```sh
NIGHTCITY_BUILD_MODE=release \
NIGHTCITY_RELEASE_INPUTS_DIR=/path/to/verified-compatibility-dependencies \
NIGHTCITY_NATIVE20_PAYLOAD=/path/to/verified-steam-251-payload \
NIGHTCITY_NATIVE20_GOG_PAYLOAD=/path/to/verified-gog-251-payload \
NIGHTCITY_OPTIONAL_251_SOURCE=/path/to/pinned-251-mod-inputs \
./launcher/build-app.sh
```

`NIGHTCITY_RELEASE_INPUTS_DIR` must pass the existing dependency validator.
Alternatively, build those compatibility dependencies from the original inputs:

```sh
NIGHTCITY_BUILD_MODE=release \
NIGHTCITY_BASELINE_ZIP=/path/to/NightCity-Console-for-Mac.zip \
NATIVE25_DIR=/path/to/accepted-prebuilt-2.5/red4ext \
NCTOOL_PUBLISH_DIR=/path/to/nctool-publish \
NIGHTCITY_NATIVE20_PAYLOAD=/path/to/verified-steam-251-payload \
NIGHTCITY_NATIVE20_GOG_PAYLOAD=/path/to/verified-gog-251-payload \
NIGHTCITY_OPTIONAL_251_SOURCE=/path/to/pinned-251-mod-inputs \
./launcher/build-app.sh
```

For a 2.5.1 pair with pinned Developer ID signatures, use the signing script’s
`--preserve-native-signatures` option. Re-signing an already pinned plugin changes
its digest and invalidates the loader’s dependency checks. Verify the completed app
with `tools/verify-release-bundle.py` before testing it.

The native20 directory contains an exact manifest, the game-relative `payload`
tree, the self-contained original-mod preparation helper and its pinned tool
configuration. No live game installation, full compiled game script cache,
private C++ source tree or developer fixture directory is an accepted payload.
`tools/native20-payload.py` verifies its complete inventory. The supported
2.5 launcher requires this payload and does not silently use the legacy backend.
Signing refreshes only code hashes and the dependent tool manifest before the
outer application signature seals them. Non-code changes are refused.

`NATIVE25_DIR` must contain `RED4ext.dylib`, `config.ini`, `bin/red4ext_plugin_check`,
`bin/x64/cyberpunk2077_addresses.json` identifying 2.5.0, and complete
`plugins/TweakXL`, `plugins/ArchiveXL`, `plugins/Codeware`, `plugins/input_loader`
and `plugins/ModSettings` directories including
their scripts, resources and license notices. Every accepted runtime input must
match `native25/accepted-payload.json`; unknown plugin files are rejected. This
manifest identifies the prebuilt Codeware profile and the other
tested native dependencies. A signed app's libraries may differ from these input
hashes, so a release extraction is not automatically a valid build input.
Input Loader has no plugin scripts. Its MIT and dependency notices are required.
Mod Settings includes its scripts and license, with `ModSettings.archive` and
`ModSettings.archive.xl` placed in ArchiveXL's `Bundle` directory. This is the
tested automatic resource route; an external manual asset installation is not
required.

Private test metadata, test-key fixtures, native build recipes and CET-Lua
development plugins are rejected. Private Input Loader development notes and
upstream Windows installation instructions are not release inputs. The native
framework payload remains separate from the optional gameplay packages.

For 2.5.1, `tools/optional-player-251.py` stages Equipment-EX 1.3.3 and Cyberware-EX
1.7.2 Extended in `Contents/Resources/optional-mods-251`. The launcher selects the
matching catalog for the detected game version.

The older compatibility input still includes Equipment-EX 1.2.9 and
Cyberware-EX 1.5.6 from the pinned MIT inputs under `native25/optional-mods`.
The two unpacked mod folders, catalogue and license files are copied to
`Contents/Resources/optional-mods`. The schema 2 catalogue records every bundled
file hash. No optional-mod ZIP is embedded in the app. Both are optional, unchecked by default,
and offered only on game 2.5.0. See that directory’s README and source lock
for provenance, the exact compatibility adaptation and reproduction commands.
The bundle verifier checks every optional package and rejects extra files. For
1.8.1 and later it also rejects ZIP content anywhere inside the app, including
ZIPs with renamed extensions. Existing helper and framework binaries are preserved.
VA and store packages are not distributed; the launcher links to VA and imports
user-provided ZIPs or folders.

The nctool input is an explicit self-contained `osx-arm64` publish directory with
its .NET runtime and universal/arm64 `libkraken.dylib`. Use the version with the
`stageplugins`, `compat25`, `prepare-import` and `commit-import` commands and the checked
`nightcity-mod-compat.json` adapter manifest. The older public helper predates
these commands. `native25/modcompat/accepted-helper.json` pins the accepted
managed installer implementation; staging refuses an older or different helper
even if its filenames match. The remaining publish inputs are recorded in the
release inventory.
The helper source snapshot, compatibility code, pinned WolvenKit input and
raw-buffer patch are documented in
[`native25/modcompat/README.md`](../native25/modcompat/README.md). That recipe
also records the required Kraken binary input and its source-provenance limit.
Release assembly consumes the explicit helper publish directory; it does not
silently rebuild those dependencies.

Redscript 0.5.32 and the official ArchiveXL 1.27.4 input are downloaded with pinned
SHA-256 checksums and cached under `build/release-downloads`. The accepted native
ArchiveXL Bundle is preserved byte-for-byte during staging, including its `.xl`
files; the downloaded ZIP records upstream provenance.
Inputs are validated in a staging directory before replacing `build/release-deps`.
The bundle includes `release-inputs.json` recording every staged input hash;
codesigning subsequently changes Mach-O bytes, so these are provenance hashes,
not hashes of the final signed executable files.

Keep `Const.appVersion`, both version fields in `launcher/Info.plist`, and release
notes aligned. A new stable version must exceed the preceding public release. The updater checks
GitHub's latest stable release and offers its DMG as a manual download; no update
feed or automatic installation service is involved.

For 1.9 and later, the app declares macOS 15.5, matching the native game's floor.
The launcher, overlay and its Lua static library build with an explicit 15.5
deployment target. Bundle validation checks the arm64 minimum OS of every Mach-O,
including the archive helper. The build SDK may be newer; new runtime binaries
whose minimum OS is newer than 15.5 are rejected. Such inputs need tested source
rebuilds, not patched load commands.

The sole exception is the exact nine historical 2.3.1 loader/plugin binaries
from the pinned baseline. `native25/legacy-baseline.json` records each path,
original signed hash and existing minimum OS (26.0 or 27.0). Those existing
Developer ID signatures are preserved byte-for-byte; neither assembly nor final
signing replaces them. A changed or additional file cannot use this exception.
They are not installed on game 2.5. This retains the earlier 2.3.1 payload without
claiming new low-OS compatibility or a fresh gameplay test for that old game
version. The 15.5 floor applies to the game 2.5 runtime and new 1.9 features.

Validate without running the app:

```sh
python3 tools/test-release-deps.py
python3 tools/verify-release-bundle.py 'build/NightCity Console.app'
```

To sign an already tested local bundle without rebuilding or uploading:

```sh
SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
./tools/sign-notarize.sh --existing-app 'build/NightCity Console.app' --preserve-native-signatures --sign-only
```

After testing the signed candidate, preserve its exact signatures when notarizing:

```sh
SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
NOTARY_PROFILE=cyberconsole-notary \
./tools/sign-notarize.sh --existing-app 'build/NightCity Console.app' \
  --skip-signing --output-dir /path/to/release
```

This uploads only to Apple, checks that each submission is accepted, staples both
app and DMG, and verifies signatures and Gatekeeper assessment. It saves the
submission receipts, Apple logs and final package SHA-256 checksums alongside
the ZIP and DMG. It never publishes to GitHub or Nexus. `--existing-app` avoids
rerunning dependency preparation or compilation; `--skip-signing` also avoids
changing the tested executable signatures. Independently inspect the packaged
app from both containers before handing off a release.
