# Installs RE2 Horde Mode into Resident Evil 2 (2019, Steam).
# Run through "Install Horde Mode.bat". Copies REFramework (dinput8.dll), the horde scripts and the
# horde_net plugin into the game folder. Never changes any of the game's own files.

param([string]$GameDir, [switch]$SkipBackup)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$APP_ID = '883710'
$MARKER = 'horde_mode_install.json'
$SCRIPTS = @('horde_coop.lua', 'horde_hud.lua', 'horde_menu.lua', 'horde_mode.lua', 'horde_waves.lua')

function Say($text, $colour = 'Gray') { Write-Host $text -ForegroundColor $colour }
function Fail($text) {
    Say ''
    Say $text 'Red'
    Say ''
    Say 'Nothing was installed.' 'Red'
    exit 1
}

Say ''
Say '  RE2 HORDE MODE - installer' 'Red'
Say '  -------------------------------------------'
Say ''

# Files from a downloaded zip are marked as "from the internet"; clear that so the game can load them.
Get-ChildItem -LiteralPath $here -Recurse -File | Unblock-File -ErrorAction SilentlyContinue

# --- Find the game -----------------------------------------------------------------------------

function Get-SteamLibraries {
    $steam = $null
    foreach ($key in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
        $props = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if ($props.SteamPath) { $steam = $props.SteamPath; break }
        if ($props.InstallPath) { $steam = $props.InstallPath; break }
    }
    $libraries = @()
    if ($steam) {
        $steam = $steam -replace '/', '\'
        $libraries += $steam
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            foreach ($match in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $libraries += ($match.Groups[1].Value -replace '\\\\', '\')
            }
        }
    }
    # Steam keeps listing libraries on drives that are gone (unplugged disks): skip those.
    return $libraries | Select-Object -Unique | Where-Object { Test-Path -LiteralPath $_ }
}

$game = $null
$manifest = $null
if ($GameDir) { $game = $GameDir }
foreach ($library in $(if ($GameDir) { @() } else { Get-SteamLibraries })) {
    $acf = Join-Path $library "steamapps\appmanifest_$APP_ID.acf"
    if (Test-Path -LiteralPath $acf) {
        $text = Get-Content -LiteralPath $acf -Raw
        $dir = [regex]::Match($text, '"installdir"\s+"([^"]+)"').Groups[1].Value
        $candidate = Join-Path $library "steamapps\common\$dir"
        if ($dir -and (Test-Path -LiteralPath (Join-Path $candidate 're2.exe'))) {
            $game = $candidate
            $manifest = $text
            break
        }
    }
}

if (-not $game) {
    Say 'Could not find Resident Evil 2 in your Steam libraries.' 'Yellow'
    Say 'Pick the game folder (the one that contains re2.exe) in the window that opens...' 'Yellow'
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Select the Resident Evil 2 folder (contains re2.exe)'
    if ($dialog.ShowDialog() -ne 'OK') { Fail 'No folder chosen.' }
    $game = $dialog.SelectedPath
    if (-not (Test-Path -LiteralPath (Join-Path $game 're2.exe'))) { Fail "There is no re2.exe in $game" }
}
Say "Game found:  $game" 'Green'

# --- Checks ------------------------------------------------------------------------------------

# The mod targets the current (ray-tracing) version of the game, Steam's default branch. The older
# DX11 version is a Steam beta branch and needs a different REFramework build.
if ($manifest) {
    $beta = [regex]::Matches($manifest, '"BetaKey"\s+"([^"]*)"') | ForEach-Object { $_.Groups[1].Value } |
        Where-Object { $_ -and $_ -ne 'public' } | Select-Object -First 1
    if ($beta) {
        Fail ("Your game is on the Steam beta branch '$beta' (the older DX11 version).`n" +
              "Horde Mode needs the normal version. In Steam: right-click Resident Evil 2 > Properties >`n" +
              "Betas > choose 'None', let it update, then run this installer again.")
    }
}

function Test-GameRunning {
    # Only this copy of the game counts (matters with more than one install).
    return [bool](Get-Process -Name re2 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($game, [StringComparison]::OrdinalIgnoreCase) })
}
while (Test-GameRunning) {
    Say ''
    Say 'Resident Evil 2 is running. Close the game, then press Enter to carry on.' 'Yellow'
    [void](Read-Host)
}

# --- Back up the save --------------------------------------------------------------------------
# The mod blocks the game from changing records and achievements during horde games, but a copy of
# your save costs nothing.

$backupRoot = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'RE2 Horde Mode\save backups'
$stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm'
$saved = 0
foreach ($library in $(if ($SkipBackup) { @() } else { Get-SteamLibraries | Select-Object -First 1 })) {
    $userdata = Join-Path $library 'userdata'
    if (Test-Path -LiteralPath $userdata) {
        foreach ($user in Get-ChildItem -LiteralPath $userdata -Directory) {
            $remote = Join-Path $user.FullName "$APP_ID\remote"
            if (Test-Path -LiteralPath $remote) {
                $target = Join-Path $backupRoot "$stamp\$($user.Name)"
                New-Item -ItemType Directory -Force -Path $target | Out-Null
                Copy-Item -LiteralPath $remote -Destination $target -Recurse -Force
                $saved++
            }
        }
    }
}
if ($saved -gt 0) { Say "Save backed up to:  $backupRoot\$stamp" 'Green' }
else { Say 'No RE2 save found to back up (that is fine on a fresh install).' }

# --- Install -----------------------------------------------------------------------------------

$markerPath = Join-Path $game $MARKER
$record = @{ installed_reframework = $false; replaced_reframework = $false; version = 1 }
if (Test-Path -LiteralPath $markerPath) {
    $old = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
    $record.installed_reframework = [bool]$old.installed_reframework
    $record.replaced_reframework = [bool]$old.replaced_reframework
}

# REFramework (dinput8.dll). The mod's plugin is built against this exact build, so it replaces any
# other REFramework build; the one that was there is kept as dinput8.dll.before-horde.
$ourLoader = Join-Path $here 'dinput8.dll'
$loader = Join-Path $game 'dinput8.dll'
if (Test-Path -LiteralPath $loader) {
    $same = (Get-FileHash -LiteralPath $loader).Hash -eq (Get-FileHash -LiteralPath $ourLoader).Hash
    if (-not $same) {
        $keep = "$loader.before-horde"
        if (-not (Test-Path -LiteralPath $keep)) { Copy-Item -LiteralPath $loader -Destination $keep }
        $record.replaced_reframework = $true
        Say 'Your existing REFramework was kept as dinput8.dll.before-horde' 'Yellow'
    }
} else {
    $record.installed_reframework = $true
}
Copy-Item -LiteralPath $ourLoader -Destination $loader -Force

$autorun = Join-Path $game 'reframework\autorun'
$plugins = Join-Path $game 'reframework\plugins'
New-Item -ItemType Directory -Force -Path $autorun, $plugins | Out-Null
foreach ($script in $SCRIPTS) {
    Copy-Item -LiteralPath (Join-Path $here "reframework\autorun\$script") -Destination $autorun -Force
}
Copy-Item -LiteralPath (Join-Path $here 'reframework\plugins\horde_net.dll') -Destination $plugins -Force

$record | ConvertTo-Json | Set-Content -LiteralPath $markerPath -Encoding UTF8

Say ''
Say 'Installed.' 'Green'
Say ''
Say 'Start Resident Evil 2 from Steam. On the title screen choose  Horde Mode.'
Say 'To play with a friend: one of you chooses Host a Game and reads out the room code,'
Say 'the other chooses Join a Game and types the code and the server address.'
Say 'See "HOW TO PLAY.txt" for the details.'
Say ''
