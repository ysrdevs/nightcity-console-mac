#!/bin/zsh
# Removes what install.sh added. Mods you installed yourself (other plugins, r6/scripts, r6/tweaks, archives) are left alone.
# Usage: ./uninstall.sh [game folder]
set -eu
HOMEDIR="${NC251_HOME:-$HOME/.nightcity251}"
GAME="${1:-$( [[ -f "$HOMEDIR/game-path" ]] && cat "$HOMEDIR/game-path" || echo "$HOME/Library/Application Support/Steam/steamapps/common/Cyberpunk 2077")}"
[[ -d "$GAME/Cyberpunk2077.app" ]] || { echo "ERROR: game not found at: $GAME" >&2; exit 1; }
pgrep -x Cyberpunk2077 >/dev/null && { echo "ERROR: the game is running: quit it first." >&2; exit 1; }
for p in ArchiveXL Codeware ModSettings TweakXL input_loader; do
  rm -rf "$GAME/red4ext/plugins/$p" "$GAME/r6/scripts/zz_nightcity_plugins/$p"
done
rm -f "$GAME/red4ext/RED4ext.dylib" "$GAME/red4ext/config.ini" "$GAME/red4ext/bin/red4ext_plugin_check" "$GAME/red4ext/bin/x64/cyberpunk2077_addresses.json"
rm -f "$GAME/engine/tools/scc" "$GAME/engine/tools/libscc_lib.dylib"
rm -rf "$GAME/r6/cache/native20"
rmdir "$GAME/red4ext/bin/x64" "$GAME/red4ext/bin" "$GAME/engine/tools" "$GAME/r6/scripts/zz_nightcity_plugins" 2>/dev/null || true
rm -rf "$HOMEDIR/Cyberpunk2077.app" "$HOMEDIR/play.sh" "$HOMEDIR/game-path"
for d in archive engine r6 red4ext; do [[ -L "$HOMEDIR/$d" ]] && rm "$HOMEDIR/$d"; done
rmdir "$HOMEDIR" 2>/dev/null || true
echo "Removed. If you set a Steam launch option, clear it. Logs and other mods in the game folder were left in place."
