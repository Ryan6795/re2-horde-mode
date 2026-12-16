# RE2 Horde Mode

Online co-op wave survival in the police station for Resident Evil 2 (2019), ray-tracing build (TDB 70).
Built on REFramework: Lua scripts for the mode, a small C++ plugin for sockets, and a Go relay that
players connect through.

| Folder | What it is |
| --- | --- |
| `reframework/autorun/` | The mode's Lua scripts. `horde_dev.lua` and `horde_probe.lua` are dev-only and not shipped. |
| `plugin/` | `horde_net.dll`, the REFramework socket plugin. Build: `plugin\build.bat <REFramework source>` |
| `server/` | The Go relay (`cmd/relay`, default port 27915) and a test peer (`cmd/echopeer`). Build: `go build -o bin/ ./cmd/...` |
| `package/` | Installers, launchers and the player guide that go into the handout zips. |
| `tools/` | Packaging (`make_package.ps1`) and dev tools: live Lua bridge (`dev.sh`, `devcmd.py`), offline type-database reader (`tdb.py`), screenshots (`shot.ps1`). |

## Packaging

Build the plugin and the relay, then run:

    powershell -File tools\make_package.ps1 [-Game "<RE2 folder>"]

This writes `build\RE2-Horde-Mode.zip` (players) and `build\RE2-Horde-Mode-Host.zip` (the relay host).
REFramework's `dinput8.dll` is taken from the installed game, so the tested build is the one handed out.
