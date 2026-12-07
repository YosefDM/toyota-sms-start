# rig-down.ps1 — tear the whole rig down so the owner (dad) gets a fully responsive PC.
# Run by rig-watcher.ps1 the moment real keyboard/mouse input is detected.
$ErrorActionPreference = "SilentlyContinue"
$SDK = "$env:LOCALAPPDATA\Android\Sdk"
$ADB = "$SDK\platform-tools\adb.exe"
$log = "C:\Users\admin\toyota-sms-start\rig\rig-down.log"
"$(Get-Date -Format 'HH:mm:ss') === rig-down ===" | Out-File $log -Append -Encoding utf8

# graceful emulator shutdown first (saves the data partition cleanly so the session persists)
& $ADB emu kill 2>$null
Start-Sleep 2
Get-Process qemu-system-x86_64-headless,emulator,crashpad_handler -ErrorAction SilentlyContinue | Stop-Process -Force
Get-Process cloudflared -ErrorAction SilentlyContinue | Stop-Process -Force
# kill our python processes (server + frida driver) — but not other python the user may run
Get-CimInstance Win32_Process -Filter "Name='python.exe'" |
    Where-Object { $_.CommandLine -match 'run_server|run_frida' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
"$(Get-Date -Format 'HH:mm:ss') rig stopped" | Out-File $log -Append -Encoding utf8
