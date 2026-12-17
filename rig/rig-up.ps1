# rig-up.ps1 — bring the whole Toyota rig up, untended. Idempotent-ish: kills stale instances first.
# Run by rig-watcher.ps1 when the owner (dad) has been idle long enough that the PC is "his to leave".
$ErrorActionPreference = "SilentlyContinue"
$SDK   = "$env:LOCALAPPDATA\Android\Sdk"
$ADB   = "$SDK\platform-tools\adb.exe"
$EMU   = "$SDK\emulator\emulator.exe"
$ROOT  = "C:\Users\admin\toyota-sms-start"
$VENV  = "$ROOT\.venv\Scripts\python.exe"
$CF    = "C:\Users\admin\tools\cloudflared.exe"
$CFTOK = Get-Content "C:\Users\admin\tools\new_tunnel_token.txt" -Raw
$log   = "$ROOT\rig\rig-up.log"
function Log($m){ "$(Get-Date -Format 'HH:mm:ss') $m" | Out-File $log -Append -Encoding utf8 }

Log "=== rig-up starting ==="

# 1) emulator (software GPU ONLY — never -gpu host on this remote box), 3GB, 720x1280 is in config.ini
if (-not (Get-Process qemu-system-x86_64-headless -ErrorAction SilentlyContinue)) {
    Remove-Item "$env:USERPROFILE\.android\avd\toyota_test.avd\*.lock" -Force -ErrorAction SilentlyContinue
    Start-Process $EMU -ArgumentList '-avd','toyota_test','-no-snapshot','-writable-system','-gpu','swiftshader_indirect','-no-boot-anim','-no-window','-cores','4','-memory','3072','-no-audio' -WindowStyle Hidden
    Log "emulator launched"
}
& $ADB wait-for-device
for ($i=0; $i -lt 60; $i++) { if ((& $ADB shell getprop sys.boot_completed) -match '1') { break }; Start-Sleep 4 }
Log "boot_completed"

# 2) per-boot device setup (root)
& $ADB shell su -c 'setenforce 0'
& $ADB shell su -c 'svc power stayon true'
& $ADB shell settings put global hide_error_dialogs 1
& $ADB shell su -c 'settings put secure location_mode 3'   # needed for STATUS location read
# frida-server: there is NO Magisk boot module installing it, so it must be started by hand every
# boot AND verified — a single nohup right after boot can lose the race with su/SELinux init and
# silently never come up (that is what forced a manual start during the 2026-12 recovery). Retry up
# to 5x until pidof confirms it, so a cold boot (incl. the nightly restart) heals itself untended.
for ($i=0; $i -lt 5; $i++) {
    $fp = (& $ADB shell su -c 'pidof frida-server')
    if ($fp -match '[0-9]') { break }
    & $ADB shell su -c 'nohup /data/local/tmp/frida-server >/dev/null 2>&1 &'
    Start-Sleep 3
}
$fp = (& $ADB shell su -c 'pidof frida-server')
if ($fp -match '[0-9]') { Log "frida-server up (pid $($fp.Trim()))" } else { Log "WARNING: frida-server NOT running after 5 tries" }
Log "device setup done"

# 3) unlock keyguard (PIN 0000 via hardware keycodes — secure bouncer rejects `input text`)
& $ADB shell input keyevent 224; Start-Sleep 1
& $ADB shell wm dismiss-keyguard; Start-Sleep 2
& $ADB shell input keyevent 7 7 7 7; Start-Sleep 1
& $ADB shell input keyevent 66; Start-Sleep 2
Log "unlocked"

# 4) bypass driver (spawn-gates the Toyota app under toyota_bypass; app auto-logs-in from saved session)
if (-not (Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -match 'run_frida' })) {
    & $ADB shell am force-stop com.toyota.oneapp
    Start-Process $VENV -ArgumentList 'scripts\host\run_frida.py','emulator-5554','scripts\frida\toyota_bypass.bundle.js' -WorkingDirectory $ROOT -WindowStyle Hidden -RedirectStandardOutput "$ROOT\drv.log" -RedirectStandardError "$ROOT\drv.err"
    Log "bypass driver launched"
}

# 5) server
if (-not (Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -match 'run_server' })) {
    Start-Process $VENV -ArgumentList 'run_server.py' -WorkingDirectory "$ROOT\server" -WindowStyle Hidden -RedirectStandardOutput "$ROOT\server\srv.log" -RedirectStandardError "$ROOT\server\srv.err"
    Log "server launched"
}

# 6) cloudflared tunnel (rig.smspilot.app)
if (-not (Get-Process cloudflared -ErrorAction SilentlyContinue)) {
    Start-Process $CF -ArgumentList 'tunnel','--no-autoupdate','run','--token',$CFTOK -WindowStyle Hidden -RedirectStandardOutput "C:\Users\admin\tools\cf_rig.log" -RedirectStandardError "C:\Users\admin\tools\cf_rig.err"
    Log "cloudflared launched"
}
Log "=== rig-up done ==="
