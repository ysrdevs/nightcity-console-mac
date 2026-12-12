#!/bin/zsh
# Compiles the mod scripts and starts Cyberpunk 2077 2.5.1 with the ported NightCity runtime. Steam must be running.
set -eu
D="${0:A:h}"                       # holds the locally signed copy of the game program
G="$(<"$D/game-path")"
[[ -d "$G/red4ext" ]] || { echo "game folder not found: $G (is the drive connected?)" >&2; exit 1; }
cd "$G"
find r6/scripts r6/tweaks r6/input archive/Mac/mod red4ext/plugins -name '._*' -delete 2>/dev/null || true
before=$(shasum -a 256 r6/cache/final.redscripts | cut -d' ' -f1)
./engine/tools/scc -compile "$G/r6/scripts" -outputCacheFile "$G/r6/cache/native20/final.redscripts" 2>&1 | grep -E 'ERROR|Output successfully saved' | tail -15
[[ "$before" == "$(shasum -a 256 r6/cache/final.redscripts | cut -d' ' -f1)" ]] || { echo "the original script cache changed; stopping." >&2; exit 1; }
[[ -f r6/cache/native20/final.redscripts ]] || { echo "the scripts did not compile." >&2; exit 1; }
[[ "${1:-}" == "--compile-only" ]] && exit 0
cd "$D"
exec env -i HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  DYLD_INSERT_LIBRARIES="$G/red4ext/RED4ext.dylib" DYLD_FORCE_FLAT_NAMESPACE=1 SteamAppId=1091500 SteamGameId=1091500 \
  NCC_DATA_DIR="$G/red4ext/nightcity-native20" \
  "$D/Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077" "-scriptsBlobPath=$G/r6/cache/native20/final.redscripts"
