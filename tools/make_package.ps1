# Builds the two zips to hand out:
#   build\RE2-Horde-Mode.zip        - for anyone playing: one-click installer, scripts, plugin, REFramework
#   build\RE2-Horde-Mode-Host.zip   - for the player hosting the relay: relay.exe and its launcher
#
# REFramework (dinput8.dll) is taken from the installed game, so the build the mod was tested with is
# the one handed out. The horde_net plugin is taken from plugin\out. Dev-only scripts are left out.
#
#   powershell -File tools\make_package.ps1 [-Game "<RE2 folder>"]

param([string]$Game = 'C:\Program Files (x86)\Steam\steamapps\common\RESIDENT EVIL 2  BIOHAZARD RE2')

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$build = Join-Path $repo 'build'
$SCRIPTS = @('horde_coop.lua', 'horde_hud.lua', 'horde_menu.lua', 'horde_mode.lua', 'horde_waves.lua')

$friend = Join-Path $build 'RE2 Horde Mode'
$host_dir = Join-Path $build 'RE2 Horde Mode - Host'
foreach ($dir in $friend, $host_dir) { if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force } }

# Player package.
$files = Join-Path $friend 'files'
New-Item -ItemType Directory -Force -Path (Join-Path $files 'reframework\autorun'), (Join-Path $files 'reframework\plugins') | Out-Null
Copy-Item -Path (Join-Path $repo 'package\friend\*') -Destination $friend -Recurse -Force
foreach ($script in $SCRIPTS) {
    Copy-Item -LiteralPath (Join-Path $repo "reframework\autorun\$script") -Destination (Join-Path $files 'reframework\autorun')
}
Copy-Item -LiteralPath (Join-Path $repo 'plugin\out\horde_net.dll') -Destination (Join-Path $files 'reframework\plugins')
Copy-Item -LiteralPath (Join-Path $Game 'dinput8.dll') -Destination $files
Copy-Item -LiteralPath (Join-Path $repo 'package\REFramework-LICENSE.txt') -Destination $files

# Host package: the relay, plus the player package's guide.
New-Item -ItemType Directory -Force -Path $host_dir | Out-Null
Copy-Item -Path (Join-Path $repo 'package\host\*') -Destination $host_dir -Force
Copy-Item -LiteralPath (Join-Path $repo 'server\bin\relay.exe') -Destination $host_dir
Copy-Item -LiteralPath (Join-Path $repo 'package\friend\HOW TO PLAY.txt') -Destination $host_dir

# Zipped with Python, not Compress-Archive: Windows PowerShell 5.1 writes backslashes into zip paths,
# which Linux (Steam Deck) unzips as single files named "files\install.ps1". Python writes forward
# slashes and marks the .sh installers executable.
python (Join-Path $repo 'tools\zip_package.py') $friend (Join-Path $build 'RE2-Horde-Mode.zip')
if ($LASTEXITCODE -ne 0) { throw 'zipping failed' }
python (Join-Path $repo 'tools\zip_package.py') $host_dir (Join-Path $build 'RE2-Horde-Mode-Host.zip')
if ($LASTEXITCODE -ne 0) { throw 'zipping failed' }
