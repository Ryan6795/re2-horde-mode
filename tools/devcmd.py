# Sends Lua to the running game through reframework/autorun/horde_dev.lua and prints the result.
# usage: devcmd.py <game folder> <file.lua | ->     ("-" reads the code from stdin)
import os
import sys
import time

# Game text can hold characters the Windows console code page lacks.
sys.stdout.reconfigure(encoding="utf-8", errors="replace")

game, src = sys.argv[1], sys.argv[2]
code = sys.stdin.read() if src == "-" else open(src, encoding="utf8").read()
d = os.path.join(game, "reframework", "data", "horde_dev")
os.makedirs(d, exist_ok=True)
cmd_id = str(int(time.time() * 1000))
out = os.path.join(d, "out_%s.txt" % cmd_id)
tmp = os.path.join(d, "cmd.tmp")
with open(tmp, "w", encoding="utf8", newline="\n") as f:
    f.write("--id %s\n%s\n" % (cmd_id, code))
os.replace(tmp, os.path.join(d, "cmd.lua"))

deadline = time.time() + float(os.environ.get("DEVCMD_TIMEOUT", "20"))
while time.time() < deadline:
    if os.path.exists(out):
        text = open(out, encoding="utf8", errors="replace").read()
        if text.endswith("--done--\n"):
            print(text[: -len("--done--\n")], end="")
            os.remove(out)
            sys.exit(0)
    time.sleep(0.1)
print("TIMEOUT: no answer from the game (is it running, with horde_dev.lua loaded?)")
sys.exit(1)
