#!/bin/zsh
# NightCity runtime for Cyberpunk 2077 2.5.1 (Steam, native Mac) - unofficial port of NightCity Console 2.0.3's runtime.
# Usage: ./install.sh [game folder] [path to "NightCity Console.app"]
# Adds files to the game folder; replaces no game file. The game program is copied and the COPY is re-signed locally.
set -eu
HERE="${0:A:h}"
GAME="${1:-$HOME/Library/Application Support/Steam/steamapps/common/Cyberpunk 2077}"
NCC="${2:-/Applications/NightCity Console.app}"
HOMEDIR="${NC251_HOME:-$HOME/.nightcity251}"
P="$NCC/Contents/Resources/native20/payload"
EXE="$GAME/Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077"
die() { echo "ERROR: $*" >&2; exit 1; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

[[ -f "$EXE" ]] || die "game not found at: $GAME  (pass your game folder as the 1st argument)"
[[ -d "$P" ]] || die "NightCity Console.app not found at: $NCC  (install v2.0.3, or pass its path as the 2nd argument)"
pgrep -x Cyberpunk2077 >/dev/null && die "the game is running: quit it first."
[[ "$(sha "$EXE")" == "f6b0dc72065b6c3c22026b7b6348fae02a3f078e8d1859c42d58b8da106575d7" ]] \
  || die "this game program is not the Steam Mac 2.5.1 build (5832355) this patch was made for. Nothing was changed."
[[ "$(sha "$P/red4ext/RED4ext.dylib")" == "e1c332bfc97bd5d85a09307c5aa9cde46c23221fd2dbd14712cf419472d2b723" \
   && "$(sha "$P/red4ext/plugins/ModSettings/ModSettings.dylib")" == "e654819b769bb8542cc0301c676e18cefd33a3bd32309e5fee96f02b560f4115" ]] \
  || die "this NightCity Console is not v2.0.3 (its runtime files differ). Nothing was changed."

echo "1/4 copying the runtime into the game folder ..."
mkdir -p "$GAME/red4ext/plugins" "$GAME/red4ext/bin/x64" "$GAME/engine/tools" "$GAME/r6/scripts/zz_nightcity_plugins" \
         "$GAME/r6/cache/native20" "$GAME/r6/tweaks" "$GAME/r6/input" "$GAME/archive/Mac/mod" "$GAME/red4ext/nightcity-native20/logs"
cp -X "$P/red4ext/RED4ext.dylib" "$P/red4ext/config.ini" "$GAME/red4ext/"
cp -X "$P/red4ext/bin/red4ext_plugin_check" "$GAME/red4ext/bin/"
cp -X "$HERE/cyberpunk2077_addresses.json" "$GAME/red4ext/bin/x64/cyberpunk2077_addresses.json"
cp -X "$P/engine/tools/scc" "$P/engine/tools/libscc_lib.dylib" "$GAME/engine/tools/"
for p in ArchiveXL Codeware ModSettings TweakXL input_loader; do
  rm -rf "$GAME/red4ext/plugins/$p"; cp -RX "$P/red4ext/plugins/$p" "$GAME/red4ext/plugins/$p"
  if [[ -d "$P/red4ext/plugins/$p/Scripts" ]]; then
    rm -rf "$GAME/r6/scripts/zz_nightcity_plugins/$p"; cp -RX "$P/red4ext/plugins/$p/Scripts" "$GAME/r6/scripts/zz_nightcity_plugins/$p"
  fi
done

echo "2/4 patching Mod Settings (it only accepts the 2.5.0 game otherwise) ..."
MS="$GAME/red4ext/plugins/ModSettings/ModSettings.dylib"
[[ "$(xxd -s 0x3d110 -l 8 -p "$MS")" == "fc6fbaa9fa6701a9" ]] || die "unexpected Mod Settings binary."
printf '\x20\x00\x80\x52\xc0\x03\x5f\xd6' | dd of="$MS" bs=1 seek=$((0x3d110)) conv=notrunc 2>/dev/null   # mov w0,#1 ; ret
codesign -f -s - "$MS" 2>/dev/null
find "$GAME/red4ext" "$GAME/engine/tools" "$GAME/r6/scripts" -name '._*' -delete 2>/dev/null || true

echo "3/4 making a locally signed copy of the game program (the Steam one is not touched) ..."
mkdir -p "$HOMEDIR"; rm -rf "$HOMEDIR/Cyberpunk2077.app"
cp -RX "$GAME/Cyberpunk2077.app" "$HOMEDIR/"
# plugins built for 2.5.0 refuse any other version label
plutil -replace CFBundleShortVersionString -string 2.5.0 "$HOMEDIR/Cyberpunk2077.app/Contents/Info.plist"
codesign -f -s - --entitlements "$HERE/entitlements.plist" "$HOMEDIR/Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077" 2>/dev/null \
  || die "could not sign the copy."
for d in archive engine r6 red4ext; do ln -sfn "$GAME/$d" "$HOMEDIR/$d"; done
print -r -- "$GAME" > "$HOMEDIR/game-path"
cp "$HERE/play.sh" "$HOMEDIR/play.sh"; chmod +x "$HOMEDIR/play.sh"

echo "4/4 test-compiling the scripts ..."
"$HOMEDIR/play.sh" --compile-only | tail -1

echo
echo "Done. Start the modded game with:   $HOMEDIR/play.sh      (Steam must be running)"
echo "Or from Steam's Play button: Cyberpunk 2077 > Properties > General > Launch Options, paste:"
echo "   $HOMEDIR/play.sh %command%"
