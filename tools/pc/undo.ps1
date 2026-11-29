# undo.ps1 - puts back what setup.ps1 -Apply changed.
#   powershell -ExecutionPolicy Bypass -File C:\AI\pc-tools\undo.ps1
#   ... -RemovePasswords   also deletes the drive passwords setup saved
# Your monitor logs and peak speeds (C:\AI\monitor) and mapped drives are left alone.
param([switch]$RemovePasswords)
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`""); if ($RemovePasswords) { $a += '-RemovePasswords' }
  Start-Process powershell -Verb RunAs -ArgumentList $a; exit
}
$backupF = Join-Path $PSScriptRoot 'backup.json'

foreach ($t in 'AI-Monitor', 'AI-Drives') {
  if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $t -Confirm:$false; Write-Host "removed startup task $t"
  }
}
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'pc-tools\\monitor\.ps1' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host 'stopped the running monitor' }
Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) 'AI Monitor.url') -ErrorAction SilentlyContinue

if (Test-Path $backupF) {
  $b = Get-Content $backupF -Raw | ConvertFrom-Json
  $keys = @{ fDenyTSConnections = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'
             UserAuthentication = 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
             fPromptForPassword = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services' }
  foreach ($n in $keys.Keys) {
    $old = $b.registry.$n
    if ($null -eq $old) { Remove-ItemProperty -Path $keys[$n] -Name $n -ErrorAction SilentlyContinue }
    else { Set-ItemProperty -Path $keys[$n] -Name $n -Value $old }
    Write-Host "restored $n = $(if ($null -eq $old) { '(not set)' } else { $old })"
  }
  if (-not $b.firewallWasOn) { Disable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue; Write-Host 'closed Remote Desktop in the firewall again' }
  if ($RemovePasswords) { foreach ($s in @($b.savedPasswordsAdded)) { if ($s) { & cmdkey "/delete:$s" | Out-Null; Write-Host "removed saved password for $s" } } }
  Rename-Item $backupF "backup-undone-$(Get-Date -Format yyyyMMdd-HHmmss).json"
} else { Write-Host 'no backup.json found - registry and firewall were not touched' }
Write-Host 'Undo finished.' -ForegroundColor Green
