#!/bin/bash
# Build "NightCity Console.app" (ad-hoc signed, for dev/testing).
# Bundles the runtime payload into Contents/Resources so the app can install it into the game.
# Release signing + notarization + .dmg is a separate step: tools/sign-notarize.sh
set -euo pipefail
cd "$(dirname "$0")/.."   # repo root
APP="build/NightCity Console.app"
MODE="${NIGHTCITY_BUILD_MODE:-development}"
DEPS="deps"
[ "$MODE" != "release" ] || DEPS="build/release-deps"

echo "==> overlay + deps"
if [ "$MODE" = "release" ] && [ -n "${NIGHTCITY_RELEASE_INPUTS_DIR:-}" ]; then
  # Reuse an explicit, fully checked compatibility payload. This avoids
  # fetching or reading a live game when preparing the isolated 2.0 app.
  python3 - "$NIGHTCITY_RELEASE_INPUTS_DIR" "$DEPS" <<'PY'
from pathlib import Path
import runpy
import shutil
import sys
h = runpy.run_path('tools/prepare-release-deps.py')
source, destination = map(lambda p: Path(p).resolve(), sys.argv[1:])
h['validate_payload'](source)
if source != destination:
    if destination.exists():
        h['validate_payload'](destination)
        shutil.rmtree(destination)
    shutil.copytree(source, destination)
h['validate_payload'](destination)
PY
else
  ./tools/fetch-deps.sh
fi
./overlay/build.sh

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp launcher/Info.plist "$APP/Contents/Info.plist"

echo "==> compiling launcher"
swiftc -O -parse-as-library -target arm64-apple-macos15.5 \
  -o "$APP/Contents/MacOS/NightCityConsole" \
  launcher/Sources/*.swift

echo "==> bundling payload into Resources"
cp runtime/red4ext_hooks.js runtime/FridaGadget.config runtime/cet_catalog.tsv "$APP/Contents/Resources/"
cp "$DEPS/RED4ext.dylib" "$DEPS/FridaGadget.dylib"    "$APP/Contents/Resources/"
cp build/libcyberconsole_overlay.dylib                  "$APP/Contents/Resources/"
# CyberModMan creator payload: seed the names file + RED4ext's config.ini (enables plugin loading) + AddressLib.
cp runtime/cybermodman/cybermodman_names.json "$APP/Contents/Resources/"
cp "$DEPS/config.ini" "$DEPS/cyberpunk2077_addresses.json" "$APP/Contents/Resources/" 2>/dev/null \
  || echo "  [warn] config.ini / cyberpunk2077_addresses.json missing from deps/ (re-run tools/fetch-deps.sh)"
# Vendor the RED4ext plugins (TweakXL + ArchiveXL) so they ship SELF-CONTAINED: both link against Homebrew
# spdlog/fmt/yaml-cpp (/opt/homebrew/...), which do not exist on a user's Mac -> the plugins fail to load and
# the cybermodman_tweakReload/archiveReload exports go missing. vendor-plugin.sh copies each plugin + those 3
# dylibs into its plugin folder with @loader_path refs. The launcher deploys Resources/plugins -> red4ext/plugins.
mkdir -p "$APP/Contents/Resources/plugins"
if [ "$MODE" = "release" ]; then
  # These are the exact self-contained plugin trees shipped in the public baseline.
  ditto "$DEPS/plugins" "$APP/Contents/Resources/plugins"
  cp "$DEPS/release-inputs.json" "$APP/Contents/Resources/"
else
  bash tools/vendor-plugin.sh deps/TweakXL.dylib   "$APP/Contents/Resources/plugins/TweakXL"
  bash tools/vendor-plugin.sh deps/ArchiveXL.dylib "$APP/Contents/Resources/plugins/ArchiveXL"
fi

# Native macOS RED4ext + TweakXL + ArchiveXL for game 2.5 (deps/native25, from fetch-deps.sh NATIVE25_DIR). Their
# own red4ext/ layout is kept; the launcher installs this tree instead of the 2.3.1 loader and plugins on 2.5.
if [ -f "$DEPS/native25/RED4ext.dylib" ]; then
  echo "==> bundling the native 2.5 loader + plugins"
  rsync -a --exclude '._*' "$DEPS/native25/" "$APP/Contents/Resources/native25/"
  cp runtime/native25/config.ini "$APP/Contents/Resources/native25/"
else
  echo "  [warn] deps/native25 missing (set NATIVE25_DIR for tools/fetch-deps.sh) - on 2.5 only the console installs"
fi

echo "==> bundling game 2.5 exploration scripts"
if [ "$MODE" = "release" ]; then
  python3 tools/prepare-exploration.py --output "$APP/Contents/Resources/exploration" \
    --release-inputs "$APP/Contents/Resources/release-inputs.json"
else
  python3 tools/prepare-exploration.py --output "$APP/Contents/Resources/exploration"
fi

echo "==> bundling optional Equipment-EX and Cyberware-EX folders"
if [ "$MODE" = "release" ]; then
  ditto "$DEPS/optional-mods" "$APP/Contents/Resources/optional-mods"
else
  python3 tools/prepare-optional-mods.py --output "$APP/Contents/Resources/optional-mods"
fi

echo "==> bundling nctool mod engine (drag-drop installer)"
# nctool is the cp2077 archive/mod engine. Publish it self-contained (multi-file: the single-file variant
# tucks libkraken into a lib/ subfolder the runtime can't find) so the shipped app needs no dotnet; the
# launcher shells out to Resources/nctool/nctool. Set NCTOOL_SRC to override the location.
NCTOOL_SRC="${NCTOOL_SRC:-$HOME/cp2077/_tools/nctool}"
if [ "$MODE" = "release" ]; then
  ditto "$DEPS/nctool" "$APP/Contents/Resources/nctool"
elif [ -d "$NCTOOL_SRC" ]; then
  DOTNET="$(command -v dotnet || echo "$HOME/.dotnet/dotnet")"
  rm -rf build/nctool-pub
  "$DOTNET" publish "$NCTOOL_SRC" -c Release -r osx-arm64 --self-contained true \
    -p:PublishSingleFile=false -o build/nctool-pub >/dev/null
  rm -f build/nctool-pub/*.pdb
  # Bundle the whole self-contained publish (exe + .NET runtime + libkraken.dylib) into Resources/nctool/.
  rm -rf "$APP/Contents/Resources/nctool"
  ditto build/nctool-pub "$APP/Contents/Resources/nctool"
  echo "  bundled nctool self-contained ($(ls "$APP/Contents/Resources/nctool" | wc -l | tr -d ' ') files)"
else
  echo "  [warn] nctool source not found at $NCTOOL_SRC - the mod installer will show 'helper missing'."
  echo "         Set NCTOOL_SRC=/path/to/cp2077/_tools/nctool and rebuild to enable drag-drop mod install."
fi

echo "==> bundling redscript compiler (scc)"
# jac3km4/redscript's scc (arm64) + its dylib. The launcher deploys them to <game>/engine/tools/ and
# runs scc -compile before every launch so drag-dropped .reds script mods just work. Rust AOT binary:
# no JIT entitlements needed; sign-notarize.sh's Resources Mach-O loop signs both automatically.
mkdir -p "$APP/Contents/Resources/scc"
SCC_DEPS="$DEPS"
[ "$MODE" != "release" ] || SCC_DEPS="$DEPS/scc"
if cp "$SCC_DEPS/scc" "$SCC_DEPS/libscc_lib.dylib" "$APP/Contents/Resources/scc/" 2>/dev/null; then
  if [ -f "$SCC_DEPS/LICENSE" ]; then
    cp "$SCC_DEPS/LICENSE" "$APP/Contents/Resources/scc/"
  fi
  chmod +x "$APP/Contents/Resources/scc/scc"
  echo "  bundled scc + libscc_lib.dylib"
else
  echo "  [warn] scc missing from deps/ (re-run tools/fetch-deps.sh) - script mods won't compile"
fi

if [ -n "${NIGHTCITY_NATIVE20_PAYLOAD:-}" ]; then
  echo "==> bundling the explicit native 2.0 release payload"
  python3 tools/native20-payload.py "$NIGHTCITY_NATIVE20_PAYLOAD" --stage "$APP/Contents/Resources/native20"
fi
if [ -n "${NIGHTCITY_NATIVE20_GOG_PAYLOAD:-}" ]; then
  if [ ! -f "$APP/Contents/Resources/native20/manifest.json" ]; then
    echo "GOG requires the matching Steam profile and shared preparation tools." >&2
    exit 1
  fi
  python3 tools/native20-payload.py "$NIGHTCITY_NATIVE20_GOG_PAYLOAD" --storefront gog --stage "$APP/Contents/Resources/native20-gog"
fi

if [ -n "${NIGHTCITY_OPTIONAL_251_SOURCE:-}" ]; then
  python3 tools/optional-player-251.py --resources "$APP/Contents/Resources" --source "$NIGHTCITY_OPTIONAL_251_SOURCE"
fi

if [ "$MODE" = "release" ]; then
  python3 tools/verify-release-bundle.py "$APP" --check-inputs
fi

if [ -f assets/icon.png ]; then
  echo "==> generating app icon (AppIcon.icns from assets/icon.png)"
  ICONSET="build/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z "$s" "$s"             assets/icon.png --out "$ICONSET/icon_${s}x${s}.png"    >/dev/null
    sips -z "$((s*2))" "$((s*2))" assets/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$ICONSET"
fi

echo "==> ad-hoc signing"
# On exFAT/FAT volumes macOS writes "._*" AppleDouble sidecars next to every file; codesign treats them as unsigned
# nested code and refuses the bundle.
find "$APP" -name '._*' -delete
if [ "$MODE" = "release" ]; then
  # Retain the pinned legacy libraries' valid Developer ID signatures byte-for-byte.
  # Final release signing handles new nested code through sign-notarize.sh.
  codesign -s - --force "$APP" >/dev/null
else
  codesign -s - --deep --force "$APP" >/dev/null
fi
echo "built $APP"
echo "Run it:  open \"$APP\"   (first launch may need right-click -> Open until notarized)"
