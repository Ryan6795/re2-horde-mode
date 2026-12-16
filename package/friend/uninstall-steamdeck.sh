#!/bin/bash
# Removes RE2 Horde Mode on a Steam Deck / Linux. Desktop Mode: right-click > Run In Konsole.
# Removes only what the installer put in; puts back a REFramework build it replaced.

set -euo pipefail
APP_ID=883710
MARKER=horde_mode_install.json
SCRIPTS=(horde_coop.lua horde_hud.lua horde_menu.lua horde_mode.lua horde_waves.lua)
finish() { echo; read -r -p "Press Enter to close." _ || true; exit "${1:-0}"; }

STEAM=""
for candidate in "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root" \
                 "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"; do
    if [ -d "$candidate/steamapps" ]; then STEAM="$(cd "$candidate" && pwd -P)"; break; fi
done
[ -n "$STEAM" ] || { echo "Could not find Steam."; finish 1; }

libraries=("$STEAM")
if [ -f "$STEAM/steamapps/libraryfolders.vdf" ]; then
    while IFS= read -r path; do [ -d "$path" ] && libraries+=("$path"); done \
        < <(sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$STEAM/steamapps/libraryfolders.vdf")
fi
GAME=""
for library in "${libraries[@]}"; do
    acf="$library/steamapps/appmanifest_$APP_ID.acf"
    [ -f "$acf" ] || continue
    dir="$(sed -n 's/^[[:space:]]*"installdir"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$acf" | head -n 1)"
    if [ -f "$library/steamapps/common/$dir/$MARKER" ]; then GAME="$library/steamapps/common/$dir"; break; fi
done
[ -n "$GAME" ] || { echo "Horde Mode is not installed in any Steam library."; finish 1; }

while pgrep -f 're2\.exe' > /dev/null 2>&1; do
    echo "Resident Evil 2 is running. Close the game, then press Enter to carry on."
    read -r _
done

for script in "${SCRIPTS[@]}"; do rm -f "$GAME/reframework/autorun/$script"; done
rm -f "$GAME/reframework/plugins/horde_net.dll" "$GAME/reframework/data/horde_menu.json"

if [ -f "$GAME/dinput8.dll.before-horde" ]; then
    mv -f "$GAME/dinput8.dll.before-horde" "$GAME/dinput8.dll"
    echo "Your previous REFramework was put back."
elif grep -q '"installed_reframework": *true' "$GAME/$MARKER"; then
    rm -f "$GAME/dinput8.dll"
    echo "REFramework (installed by Horde Mode) was removed."
    echo "You can also clear the launch option WINEDLLOVERRIDES=... from the game's Steam properties."
fi
rm -f "$GAME/$MARKER"

echo
echo "Horde Mode removed. Save backups (if any) are in ~/RE2 Horde Mode/save backups."
finish 0
