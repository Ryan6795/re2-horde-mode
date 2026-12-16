#!/bin/sh
# usage: tools/dev.sh < code.lua   Runs Lua in the game. Helpers from tools/dev_helpers.lua print through emit().
G="C:/Program Files (x86)/Steam/steamapps/common/RESIDENT EVIL 2  BIOHAZARD RE2"
{ echo "emit = print"; cat "${1:--}"; } | python -I "$(dirname "$0")/devcmd.py" "$G" -
