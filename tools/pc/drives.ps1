# drives.ps1 - maps the drives in drives.txt. The AI-Drives task runs it at every logon.
# Passwords come from Windows Credential Manager (setup.ps1 saved them). Retries for a
# minute because the network is often not ready yet right after logon.
$list = Join-Path $PSScriptRoot 'drives.txt'
$log  = 'C:\AI\monitor\drives.log'
New-Item -ItemType Directory -Force -Path (Split-Path $log) | Out-Null
function Log($m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" | Add-Content $log }
if (-not (Test-Path $list)) { Log 'no drives.txt'; exit }

$drives = Get-Content $list | Where-Object { $_ -match '^\s*([A-Za-z]:)\s+(\\\\\S+)' } | ForEach-Object {
  $null = $_ -match '^\s*([A-Za-z]:)\s+(\\\\\S+)'; [pscustomobject]@{ L = $Matches[1].ToUpper(); P = $Matches[2] } }

for ($try = 1; $try -le 6; $try++) {
  $left = @()
  foreach ($d in $drives) {
    $map = (& net use $d.L 2>$null) -join ' '
    if ($map -match [regex]::Escape($d.P) -and (Test-Path "$($d.L)\")) { continue }          # already fine
    if ($map -match '(?i)remote name') { & net use $d.L /delete /y 2>$null | Out-Null }      # stale or disconnected: remap
    $r = (& net use $d.L $d.P /persistent:yes 2>&1) -join ' '
    if ($LASTEXITCODE -eq 0) { Log "$($d.L) -> $($d.P) mapped" } else { $left += $d; if ($try -eq 6) { Log "$($d.L) -> $($d.P) FAILED: $r" } }
  }
  if (-not $left) { Log "all $(@($drives).Count) drive(s) OK"; break }
  $drives = $left
  Start-Sleep -Seconds 10
}
