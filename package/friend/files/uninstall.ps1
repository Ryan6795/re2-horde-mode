# Removes RE2 Horde Mode from Resident Evil 2. Run through "Uninstall Horde Mode.bat".
# Removes only what the installer put in; puts back a REFramework build it replaced.

param([string]$GameDir, [switch]$SkipBackup)

$ErrorActionPreference = 'Stop'
$APP_ID = '883710'
$MARKER = 'horde_mode_install.json'
$SCRIPTS = @('horde_coop.lua', 'horde_hud.lua', 'horde_menu.lua', 'horde_mode.lua', 'horde_waves.lua')

function Say($text, $colour = 'Gray') { Write-Host $text -ForegroundColor $colour }

$game = $GameDir
foreach ($key in $(if ($GameDir) { @() } else { @( 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam') })) {
    $props = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
    $steam = if ($props.SteamPath) { $props.SteamPath } else { $props.InstallPath }
    if (-not $steam) { continue }
    $steam = $steam -replace '/', '\'
    $libraries = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf) {
        foreach ($m in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw), '"path"\s+"([^"]+)"')) { $libraries += ($m.Groups[1].Value -replace '\\\\', '\') }
    }
    foreach ($library in $libraries | Select-Object -Unique | Where-Object { Test-Path -LiteralPath $_ }) {
        $acf = Join-Path $library "steamapps\appmanifest_$APP_ID.acf"
        if (Test-Path -LiteralPath $acf) {
            $dir = [regex]::Match((Get-Content -LiteralPath $acf -Raw), '"installdir"\s+"([^"]+)"').Groups[1].Value
            $candidate = Join-Path $library "steamapps\common\$dir"
            if (Test-Path -LiteralPath (Join-Path $candidate $MARKER)) { $game = $candidate; break }
        }
    }
    if ($game) { break }
}
if (-not $game) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Select the Resident Evil 2 folder (contains re2.exe)'
    if ($dialog.ShowDialog() -ne 'OK') { Say 'No folder chosen; nothing removed.' 'Red'; exit 1 }
    $game = $dialog.SelectedPath
}

function Test-GameRunning {
    # Only this copy of the game counts (matters with more than one install).
    return [bool](Get-Process -Name re2 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($game, [StringComparison]::OrdinalIgnoreCase) })
}
while (Test-GameRunning) {
    Say 'Resident Evil 2 is running. Close the game, then press Enter to carry on.' 'Yellow'
    [void](Read-Host)
}

$record = $null
$markerPath = Join-Path $game $MARKER
if (Test-Path -LiteralPath $markerPath) { $record = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json }

foreach ($script in $SCRIPTS) {
    Remove-Item -LiteralPath (Join-Path $game "reframework\autorun\$script") -ErrorAction SilentlyContinue
}
Remove-Item -LiteralPath (Join-Path $game 'reframework\plugins\horde_net.dll') -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $game 'reframework\data\horde_menu.json') -ErrorAction SilentlyContinue

$loader = Join-Path $game 'dinput8.dll'
$keep = "$loader.before-horde"
if (Test-Path -LiteralPath $keep) {
    Move-Item -LiteralPath $keep -Destination $loader -Force
    Say 'Your previous REFramework was put back.' 'Green'
} elseif ($record -and $record.installed_reframework) {
    Remove-Item -LiteralPath $loader -ErrorAction SilentlyContinue
    Say 'REFramework (installed by Horde Mode) was removed.' 'Green'
}
Remove-Item -LiteralPath $markerPath -ErrorAction SilentlyContinue

Say ''
Say 'Horde Mode removed.' 'Green'
Say 'Your save backups (if any) are still in Documents\RE2 Horde Mode\save backups.'
