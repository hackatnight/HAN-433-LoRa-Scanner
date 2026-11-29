# setup.ps1 - run on the PC you Remote Desktop INTO (the "master" PC).
#
# What it sets up (all survive a reboot):
#   * the router + system monitor, started at every logon, restarted if it crashes,
#     with a desktop shortcut to its live page (http://localhost:8765)
#   * your network drives, mapped at every logon, passwords kept in Windows' own
#     Credential Manager (never written to a file)
#   * Remote Desktop on, with saved passwords allowed, so the PC you connect from can
#     log straight in to your desktop. The password itself stays ON - see README.
#
# TEST FIRST (default): checks everything and prints what it WOULD change. Changes nothing.
#     powershell -ExecutionPolicy Bypass -File C:\AI\pc-tools\setup.ps1
# APPLY: does it, then checks that each part works. Old settings are saved for undo.ps1.
#     powershell -ExecutionPolicy Bypass -File C:\AI\pc-tools\setup.ps1 -Apply
#
# Drives: put one per line in drives.txt next to this script, like
#     Z: \\NAS\media
#     Y: \\192.168.1.20\backup
# If drives.txt is missing, the test writes one from the drives you have mapped now.
param(
  [switch]$Apply,
  [string]$AiRoot = 'C:\AI'
)
$ErrorActionPreference = 'Continue'

# --- run as admin (needed for Remote Desktop settings and startup tasks) ---
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  Write-Host 'Asking for admin rights...'
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`"", '-AiRoot', "`"$AiRoot`"")
  if ($Apply) { $a += '-Apply' }
  Start-Process powershell -Verb RunAs -ArgumentList $a
  exit
}

$src     = $PSScriptRoot
$tools   = Join-Path $AiRoot 'pc-tools'
$backupF = Join-Path $tools 'backup.json'
$user    = "$env:USERDOMAIN\$env:USERNAME"
$mode    = if ($Apply) { 'APPLY' } else { 'TEST (nothing will be changed)' }
$fails   = 0
$total = 6; $step = 0
function Step($what) { $script:step++; Write-Progress -Activity "Setup - $mode" -Status $what -PercentComplete ([int](100 * ($script:step - 1) / $total)); Write-Host ''; Write-Host "== $what" -ForegroundColor Cyan }
function Ok($m)    { Write-Host "  OK    $m" -ForegroundColor Green }
function Would($m) { Write-Host "  WOULD $m" -ForegroundColor Yellow }
function Did($m)   { Write-Host "  DONE  $m" -ForegroundColor Green }
function Bad($m)   { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fails++ }
function Note($m)  { Write-Host "        $m" }

Write-Host "Setup in $mode mode for $user" -ForegroundColor Cyan

# --- backup of everything we may change (first apply only, so undo goes back to the original) ---
$tsKey  = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'
$rdpKey = 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
$polKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
function RegGet($k, $n) { try { (Get-ItemProperty -Path $k -Name $n -ErrorAction Stop).$n } catch { $null } }
$backup = $null
if (Test-Path $backupF) { $backup = Get-Content $backupF -Raw | ConvertFrom-Json }
$cur = [ordered]@{
  fDenyTSConnections = RegGet $tsKey 'fDenyTSConnections'
  UserAuthentication = RegGet $rdpKey 'UserAuthentication'
  fPromptForPassword = RegGet $polKey 'fPromptForPassword'
}
$fwOn = [bool](Get-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -eq 'True' })

# ============ 1. copy the tools into C:\AI\pc-tools ============
Step "Tools folder $tools"
$files = 'monitor.ps1', 'drives.ps1', 'undo.ps1', 'rdp-client.ps1', 'README.md'
$missing = $files | Where-Object { -not (Test-Path (Join-Path $src $_)) }
if ($missing) { Bad "missing next to setup.ps1: $($missing -join ', ')" }
if ($Apply) {
  New-Item -ItemType Directory -Force -Path $tools | Out-Null
  if (-not $backup) {
    [ordered]@{ created = (Get-Date -Format s); registry = $cur; firewallWasOn = $fwOn; savedPasswordsAdded = @() } |
      ConvertTo-Json -Depth 4 | Set-Content $backupF
    Did "original settings saved to $backupF (used by undo.ps1)"
  }
  if ($src.TrimEnd('\') -ne $tools.TrimEnd('\')) {
    ($files + 'setup.ps1' + 'drives.txt') | ForEach-Object { $f = Join-Path $src $_; if (Test-Path $f) { Copy-Item $f $tools -Force } }
  }
  Did "tools are in $tools"
} else { Would "copy the scripts to $tools" }

# ============ 2. monitor ============
Step 'Router + system monitor'
Note 'taking two readings 5 seconds apart...'
$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $src 'monitor.ps1') -Once 2>&1
$out | ForEach-Object { Note "$_" }
if ($LASTEXITCODE -ne 0) { Bad 'monitor test did not finish' } else { Ok 'monitor reads the PC' }
if ("$out" -match 'NOT found over UPnP') {
  Note 'Router did not answer UPnP. Speeds will be this PC only. Turn on UPnP in the router'
  Note 'settings, or tell Claude the router model for a direct connection (also needed for temperature).'
}

# ============ 3. drives ============
Step 'Network drives'
$drivesTxt = Join-Path $src 'drives.txt'
if (-not (Test-Path $drivesTxt)) {
  $now = @(Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object { $_.LocalPath -match '^[A-Z]:$' } | ForEach-Object { "$($_.LocalPath) $($_.RemotePath)" })
  # net use shows the drives mapped in the normal (non-admin) session too
  $now += (& net use 2>$null) | ForEach-Object { if ($_ -match '^\S*\s+([A-Z]:)\s+(\\\\\S+)') { "$($Matches[1]) $($Matches[2])" } }
  $now = $now | Sort-Object -Unique
  @('# One drive per line:  Z: \\server\share     (lines starting with # are ignored)') + $now | Set-Content $drivesTxt
  if ($now) { Ok "wrote drives.txt from the $($now.Count) drive(s) mapped now - check it and add any missing" }
  else { Bad "no drives mapped now - add yours to $drivesTxt and run again" }
}
$drives = @(Get-Content $drivesTxt | Where-Object { $_ -match '^\s*([A-Za-z]:)\s+(\\\\\S+)' } | ForEach-Object {
  $null = $_ -match '^\s*([A-Za-z]:)\s+(\\\\\S+)'; [pscustomobject]@{ Letter = $Matches[1].ToUpper(); Path = $Matches[2]; Server = ($Matches[2] -split '\\')[2] } })
$servers = $drives | Select-Object -ExpandProperty Server -Unique
foreach ($d in $drives) {
  if (Test-Path $d.Path) { Ok "$($d.Letter) $($d.Path) is reachable" }
  else { Note "$($d.Letter) $($d.Path) not reachable from this admin window yet (normal if it needs a password)" }
}
$savedCreds = (& cmdkey /list 2>$null) -join "`n"
foreach ($sv in $servers) {
  if ($savedCreds -match "(?i)target=.*\b$([regex]::Escape($sv))\b") { Ok "password for $sv is already saved"; continue }
  if ($Apply) {
    $u = Read-Host "  Username for \\$sv (Enter = no password needed)"
    if ($u) {
      Write-Host "  Type the password for $u on $sv (it goes straight into Windows Credential Manager):"
      & cmdkey "/add:$sv" "/user:$u" /pass
      if ($LASTEXITCODE -eq 0) {
        Did "password for $sv saved"
        $b = Get-Content $backupF -Raw | ConvertFrom-Json; $b.savedPasswordsAdded = @($b.savedPasswordsAdded) + $sv
        $b | ConvertTo-Json -Depth 4 | Set-Content $backupF
      } else { Bad "could not save the password for $sv" }
    }
  } else { Would "ask for the username/password of $sv once and save it in Credential Manager" }
}
if ($drives.Count) {
  if ($Apply) { Did 'drives will be mapped by the logon task (step 5)' } else { Would "map $($drives.Count) drive(s) at every logon" }
}

# ============ 4. Remote Desktop (this PC is the one you connect to) ============
Step 'Remote Desktop'
$ed = (Get-CimInstance Win32_OperatingSystem).Caption
if ($ed -match '(?i)home') {
  Bad "$ed cannot accept Remote Desktop connections (needs Pro). Skipping this part."
} else {
  if ($cur.fDenyTSConnections -eq 0) { Ok 'Remote Desktop is on' }
  elseif ($Apply) { Set-ItemProperty $tsKey fDenyTSConnections 0; Did 'turned Remote Desktop on' } else { Would 'turn Remote Desktop on' }

  if ($cur.UserAuthentication -eq 1) { Ok 'Network Level Authentication is on (blocks password-guessing at the login screen)' }
  elseif ($Apply) { Set-ItemProperty $rdpKey UserAuthentication 1; Did 'turned Network Level Authentication on' } else { Would 'turn Network Level Authentication on' }

  if ($cur.fPromptForPassword -eq 1) {
    if ($Apply) { Set-ItemProperty $polKey fPromptForPassword 0; Did 'allowed saved passwords (the PC was forcing a password prompt every time)' }
    else { Would 'allow saved passwords (a policy here forces a password prompt every time)' }
  } else { Ok 'saved passwords are allowed' }

  if ($fwOn) { Ok 'firewall lets Remote Desktop in' }
  elseif ($Apply) { Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'; Did 'opened Remote Desktop in the firewall' } else { Would 'open Remote Desktop in the firewall (local network)' }

  $msa = (Get-LocalUser -Name $env:USERNAME -ErrorAction SilentlyContinue).PrincipalSource -eq 'MicrosoftAccount'
  $ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.PrefixOrigin -ne 'WellKnown' -and $_.IPAddress -notmatch '^169\.' } | Select-Object -First 1).IPAddress
  Note ''
  Note "To connect from another device use:  PC: $env:COMPUTERNAME  (or $ip)"
  if ($msa) { Note "  user: your Microsoft account email, password: your Microsoft account password (NOT the PIN)" }
  else { Note "  user: $user and this account's Windows password" }
  if ($msa -and (RegGet 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device' 'DevicePasswordLessBuildVersion') -eq 2) {
    Note '  Windows is set to "Windows Hello sign-in only". Remote Desktop needs the real password:'
    Note '  Settings > Accounts > Sign-in options > turn OFF "only allow Windows Hello sign-in", then sign in once with the password.'
  }
}

# ============ 5. startup tasks ============
Step 'Start on every logon'
$ps = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$tasks = @(
  @{ Name = 'AI-Monitor'; File = 'monitor.ps1'; Level = 'Highest'; Delay = 'PT20S' },   # admin: needed for board temperature
  @{ Name = 'AI-Drives';  File = 'drives.ps1';  Level = 'Limited'; Delay = 'PT15S' }    # normal: so Explorer sees the drives
)
foreach ($t in $tasks) {
  if ($t.Name -eq 'AI-Drives' -and -not $drives.Count) { continue }
  $exists = Get-ScheduledTask -TaskName $t.Name -ErrorAction SilentlyContinue
  if (-not $Apply) { Would "$(if ($exists) { 'replace' } else { 'create' }) startup task $($t.Name) (at logon, hidden, restarts if it stops)"; continue }
  $act = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$(Join-Path $tools $t.File)`""
  $trg = New-ScheduledTaskTrigger -AtLogOn -User $user; $trg.Delay = $t.Delay
  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
           -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
  $pri = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel $t.Level
  Register-ScheduledTask -TaskName $t.Name -Action $act -Trigger $trg -Settings $set -Principal $pri -Force | Out-Null
  Start-ScheduledTask -TaskName $t.Name
  Did "startup task $($t.Name) created and started"
}
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'AI Monitor.url'
if ($Apply) { "[InternetShortcut]`r`nURL=http://localhost:8765/" | Set-Content $lnk; Did 'desktop shortcut "AI Monitor"' } else { Would 'put an "AI Monitor" shortcut on the desktop' }

# ============ 6. check it all works ============
Step 'Check'
if ($Apply) {
  Start-Sleep -Seconds 12
  try { $r = Invoke-WebRequest -UseBasicParsing http://localhost:8765/data -TimeoutSec 5; if ($r.StatusCode -eq 200) { Ok 'monitor page answers at http://localhost:8765' } }
  catch { Bad "monitor page not answering yet - check Task Scheduler > AI-Monitor" }
  foreach ($t in $tasks) { $s = Get-ScheduledTask -TaskName $t.Name -ErrorAction SilentlyContinue; if ($s) { Ok "$($t.Name) task: $($s.State)" } }
  if ($drives.Count) {
    $log = Join-Path $AiRoot 'monitor\drives.log'
    if (Test-Path $log) { Get-Content $log -Tail ($drives.Count + 1) | ForEach-Object { Note $_ } }
  }
  Write-Host ''
  Write-Host 'Last test: restart the PC, log in, and check the drives and the AI Monitor page come back.' -ForegroundColor Cyan
  Write-Host "To put everything back:  powershell -ExecutionPolicy Bypass -File $tools\undo.ps1"
} else {
  Write-Host ''
  if ($fails) { Write-Host "$fails problem(s) above. Fix those, then run again." -ForegroundColor Red }
  else { Write-Host 'Test passed. To make it permanent, run again with -Apply' -ForegroundColor Green }
}
Write-Progress -Activity "Setup - $mode" -Completed
