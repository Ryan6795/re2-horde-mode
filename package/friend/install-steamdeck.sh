#!/bin/bash
# Installs RE2 Horde Mode on a Steam Deck (or any Linux PC running RE2 through Proton).
# In Desktop Mode: right-click this file > Run In Konsole   (or in Konsole:  bash install-steamdeck.sh)
# Copies REFramework (dinput8.dll), the horde scripts and the horde_net plugin into the game folder.
# Never changes any of the game's own files.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FILES="$HERE/files"
APP_ID=883710
MARKER=horde_mode_install.json
SCRIPTS=(horde_coop.lua horde_hud.lua horde_menu.lua horde_mode.lua horde_waves.lua)
LAUNCH_OPTION='WINEDLLOVERRIDES="dinput8=n,b" %command%'

red() { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
finish() { echo; read -r -p "Press Enter to close." _ || true; exit "${1:-0}"; }
fail() { echo; red "$*"; echo; red "Nothing was installed."; finish 1; }

echo
red "  RE2 HORDE MODE - Steam Deck installer"
echo "  -------------------------------------------"
echo

# --- Find Steam and the game -------------------------------------------------------------------

STEAM=""
for candidate in "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root" \
                 "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"; do
    if [ -d "$candidate/steamapps" ]; then STEAM="$(cd "$candidate" && pwd -P)"; break; fi
done
[ -n "$STEAM" ] || fail "Could not find Steam in your home folder."

libraries=("$STEAM")
if [ -f "$STEAM/steamapps/libraryfolders.vdf" ]; then
    while IFS= read -r path; do
        [ -d "$path" ] && libraries+=("$path")      # skips SD cards that are not inserted
    done < <(sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$STEAM/steamapps/libraryfolders.vdf")
fi

GAME=""
MANIFEST=""
for library in "${libraries[@]}"; do
    acf="$library/steamapps/appmanifest_$APP_ID.acf"
    if [ -f "$acf" ]; then
        dir="$(sed -n 's/^[[:space:]]*"installdir"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$acf" | head -n 1)"
        if [ -n "$dir" ] && [ -f "$library/steamapps/common/$dir/re2.exe" ]; then
            GAME="$library/steamapps/common/$dir"
            MANIFEST="$acf"
            break
        fi
    fi
done
[ -n "$GAME" ] || fail "Resident Evil 2 is not installed in any of your Steam libraries (internal or SD card)."
green "Game found:  $GAME"

# --- Checks ------------------------------------------------------------------------------------

# The mod targets the current (ray-tracing) version, Steam's default branch; the DX11 beta branch
# needs a different REFramework build.
beta="$(sed -n 's/^[[:space:]]*"BetaKey"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$MANIFEST" | grep -v '^public$' | grep -v '^$' | head -n 1 || true)"
if [ -n "$beta" ]; then
    fail "Your game is on the Steam beta branch '$beta' (the older DX11 version).
Horde Mode needs the normal version: in Steam, Resident Evil 2 > Properties > Betas > None,
let it update, then run this installer again."
fi

while pgrep -f 're2\.exe' > /dev/null 2>&1; do
    yellow "Resident Evil 2 is running. Close the game, then press Enter to carry on."
    read -r _
done

# --- Back up the save --------------------------------------------------------------------------

stamp="$(date +%Y-%m-%d_%H-%M)"
backup_root="$HOME/RE2 Horde Mode/save backups"
saved=0
for remote in "$STEAM"/userdata/*/"$APP_ID"/remote; do
    [ -d "$remote" ] || continue
    user="$(basename "$(dirname "$(dirname "$remote")")")"
    mkdir -p "$backup_root/$stamp/$user"
    cp -a "$remote" "$backup_root/$stamp/$user/"
    saved=$((saved + 1))
done
if [ "$saved" -gt 0 ]; then green "Save backed up to:  $backup_root/$stamp"
else echo "No RE2 save found to back up (that is fine on a fresh install)."; fi

# --- Install -----------------------------------------------------------------------------------

installed_reframework=false
replaced_reframework=false
if [ -f "$GAME/$MARKER" ]; then
    grep -q '"installed_reframework": *true' "$GAME/$MARKER" && installed_reframework=true
    grep -q '"replaced_reframework": *true' "$GAME/$MARKER" && replaced_reframework=true
fi

if [ -f "$GAME/dinput8.dll" ]; then
    if ! cmp -s "$GAME/dinput8.dll" "$FILES/dinput8.dll"; then
        [ -f "$GAME/dinput8.dll.before-horde" ] || cp "$GAME/dinput8.dll" "$GAME/dinput8.dll.before-horde"
        replaced_reframework=true
        yellow "Your existing REFramework was kept as dinput8.dll.before-horde"
    fi
else
    installed_reframework=true
fi
cp "$FILES/dinput8.dll" "$GAME/dinput8.dll"

mkdir -p "$GAME/reframework/autorun" "$GAME/reframework/plugins"
for script in "${SCRIPTS[@]}"; do cp "$FILES/reframework/autorun/$script" "$GAME/reframework/autorun/"; done
cp "$FILES/reframework/plugins/horde_net.dll" "$GAME/reframework/plugins/"

printf '{\n  "installed_reframework": %s,\n  "replaced_reframework": %s,\n  "version": 1\n}\n' \
    "$installed_reframework" "$replaced_reframework" > "$GAME/$MARKER"

echo
green "Installed."
echo
yellow "ONE MORE STEP (only once): set this launch option, or the game will not load the mod:"
echo
echo "    $LAUNCH_OPTION"
echo
echo "  In Steam: Resident Evil 2 > gear icon > Properties > General > Launch Options."
echo "  (Tip: copy it from \"HOW TO PLAY.txt\" in this folder.)"
echo
echo "Then start the game and choose  Horde Mode  on the title menu."
finish 0
