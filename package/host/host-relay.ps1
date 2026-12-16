# Runs the Horde Mode co-op relay on this PC so friends can connect to it.
# Run through "Host Relay.bat" and keep the window open while you play.

param([int]$Port = 27915)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
function Say($text, $colour = 'Gray') { Write-Host $text -ForegroundColor $colour }

$relay = Join-Path $here 'relay.exe'
if (-not (Test-Path -LiteralPath $relay)) { Say "relay.exe is missing from $here" 'Red'; exit 1 }
Unblock-File -LiteralPath $relay -ErrorAction SilentlyContinue

$busy = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
if ($busy) {
    $owner = (Get-Process -Id $busy[0].OwningProcess -ErrorAction SilentlyContinue).ProcessName
    Say "Port $Port is already in use (by $owner). Close that first - maybe a relay is already running." 'Red'
    exit 1
}

Say ''
Say '  RE2 HORDE MODE - co-op relay' 'Red'
Say '  -------------------------------------------'
Say ''
Say 'Your friend types one of these as the server address in  Horde Mode > Join a Game :'
Say ''

$addresses = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }
$tailscale = $addresses | Where-Object { $_.IPAddress -like '100.*' -or $_.InterfaceAlias -like '*Tailscale*' }
$lan = $addresses | Where-Object { $_ -notin $tailscale }

if ($tailscale) {
    foreach ($a in $tailscale) { Say ("  {0,-16}  over Tailscale (works from anywhere, nothing to set up on the router)" -f $a.IPAddress) 'Green' }
}
foreach ($a in $lan) { Say ("  {0,-16}  same home network only ({1})" -f $a.IPAddress, $a.InterfaceAlias) 'Green' }
Say  '  your public IP     over the internet - needs TCP port 27915 forwarded on your router' 'Green'
Say  '                     to this PC (search "what is my IP" to find the address)' 'Green'
Say ''
Say 'You (the host) leave the server address as 127.0.0.1 and choose Host a Game.'
Say 'If Windows asks whether relay.exe may use the network, allow it.'
Say 'Keep this window open while you play. Close it to stop the relay.'
Say ''

& $relay -addr ":$Port"
