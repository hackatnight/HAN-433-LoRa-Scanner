# PC tools: monitor, drives and Remote Desktop

These scripts are for your Windows PC. They're not part of the scanner firmware.

| Script | Where to run it | What it does |
|---|---|---|
| `ai-inventory.ps1` | master PC | Read-only report of your AI setup. Paste the report to Claude. |
| `setup.ps1` | master PC | Monitor, drives and Remote Desktop. Test mode by default; `-Apply` makes the changes. |
| `undo.ps1` | master PC | Puts back everything `setup.ps1 -Apply` changed. |
| `rdp-client.ps1` | the PC you connect from | Saves the password once and makes a one-click desktop shortcut. |
| `monitor.ps1`, `drives.ps1` | (started automatically) | Run at every logon. |

## Steps
1. Copy this folder to `C:\AI\pc-tools`.
2. Test, which changes nothing: `powershell -ExecutionPolicy Bypass -File C:\AI\pc-tools\setup.ps1`
3. Check `drives.txt`, which the test fills in from the drives you have mapped now.
4. Apply: `powershell -ExecutionPolicy Bypass -File C:\AI\pc-tools\setup.ps1 -Apply`
5. Restart the PC and log in. The drives and the "AI Monitor" desktop shortcut should come back.
6. On the PC you connect from: `powershell -ExecutionPolicy Bypass -File rdp-client.ps1`

## Phone (Windows App, formerly "Microsoft Remote Desktop")
Use the Windows App on iPhone or Android. Add a PC, enter the PC name or IP that `setup.ps1`
printed, add a user account with the username and password, and keep "save password" on.
After that, tapping the PC goes straight to your desktop.

## Why the password stays on
Remote Desktop with no password would let anyone on your network, or the internet if
port 3389 is ever forwarded, straight in. Instead, your devices save the password, so you
never type it. Never forward port 3389 on the router. To reach the PC from outside your home,
use a VPN such as Tailscale.

## Router temperature
Home routers don't share their temperature over UPnP, which is how the monitor reads speeds.
Tell Claude the router model and it can add a direct connection for temperature.
