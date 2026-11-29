# rdp-client.ps1 - run on the Windows PC you connect FROM (not the master PC).
# Saves the master PC's password once in Windows Credential Manager and puts a shortcut
# on the desktop that logs straight in and shows your desktop. No admin needed.
#
#   powershell -ExecutionPolicy Bypass -File rdp-client.ps1 -Pc MASTER-PC -User "MASTER-PC\yourname"
#   ... -AllowSaved   only if it STILL asks for the password: allows saved passwords for
#                     this one PC in local policy (asks for admin)
param(
  [string]$Pc   = (Read-Host 'Master PC name or IP (setup.ps1 printed it)'),
  [string]$User = (Read-Host 'Username (setup.ps1 printed it)'),
  [switch]$AllowSaved
)
Write-Progress -Activity 'Remote Desktop shortcut' -Status 'Checking the master PC answers' -PercentComplete 10
$ok = Test-NetConnection -ComputerName $Pc -Port 3389 -InformationLevel Quiet -WarningAction SilentlyContinue
if ($ok) { Write-Host "OK    $Pc answers on the Remote Desktop port" -ForegroundColor Green }
else { Write-Host "FAIL  $Pc does not answer on port 3389. Is it on, and was setup.ps1 -Apply run there?" -ForegroundColor Red; exit 1 }

Write-Progress -Activity 'Remote Desktop shortcut' -Status 'Saving the password' -PercentComplete 40
Write-Host "Type the password for $User (stored by Windows, not in any file):"
& cmdkey "/generic:TERMSRV/$Pc" "/user:$User" /pass
if ($LASTEXITCODE -ne 0) { Write-Host 'FAIL  could not save the password' -ForegroundColor Red; exit 1 }

Write-Progress -Activity 'Remote Desktop shortcut' -Status 'Desktop shortcut' -PercentComplete 70
$rdp = Join-Path ([Environment]::GetFolderPath('Desktop')) "$Pc.rdp"
@"
full address:s:$Pc
username:s:$User
prompt for credentials:i:0
promptcredentialonce:i:1
enablecredsspsupport:i:1
authentication level:i:2
screen mode id:i:2
use multimon:i:0
dynamic resolution:i:1
smart sizing:i:1
redirectclipboard:i:1
autoreconnection enabled:i:1
bandwidthautodetect:i:1
networkautodetect:i:1
"@ | Set-Content -Path $rdp -Encoding ASCII
Write-Host "OK    shortcut on the desktop: $Pc.rdp" -ForegroundColor Green

if ($AllowSaved) {
  Write-Progress -Activity 'Remote Desktop shortcut' -Status 'Allowing saved passwords for this PC' -PercentComplete 90
  $cmd = @"
`$k='HKLM:\SOFTWARE\Policies\Microsoft\Windows\CredentialsDelegation'
New-Item -Force `$k | Out-Null; New-Item -Force "`$k\AllowSavedCredentialsWhenNTLMOnly" | Out-Null
Set-ItemProperty `$k AllowSavedCredentialsWhenNTLMOnly 1; Set-ItemProperty `$k ConcatenateDefaults_SavedCredentialsWhenNTLMOnly 1
Set-ItemProperty "`$k\AllowSavedCredentialsWhenNTLMOnly" '1' 'TERMSRV/$Pc'
gpupdate /target:computer /force | Out-Null
"@
  Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile', '-Command', $cmd
  Write-Host 'OK    saved passwords allowed for this PC only' -ForegroundColor Green
}
Write-Progress -Activity 'Remote Desktop shortcut' -Completed
Write-Host ''
Write-Host "Test now: double-click $Pc.rdp on the desktop. It should go straight to your desktop."
Write-Host 'If it still asks for the password, run this again with -AllowSaved.'
