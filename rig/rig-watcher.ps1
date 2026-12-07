# rig-watcher.ps1 — the lightweight always-on supervisor. LOCK-DRIVEN.
#
# The signal for "dad is not using the PC" is simply: the session is LOCKED.
#   LOCKED   -> dad is away            -> rig UP  (and hold the PC awake so it can receive texts)
#   UNLOCKED -> dad is (or may be) here -> rig DOWN (instant: fully responsive PC, no emulator)
#
# This cleanly handles the cases keyboard/mouse idle gets wrong — a silent video call, reading, a
# presentation are all UNLOCKED, so the rig stays down. The rig only runs once he actually locks it
# (Win+L) or walks away long enough that it auto-locks (see rig-enable-autolock.ps1). Apps that need
# the screen on (video players, screen-share) suppress the auto-lock, so it won't fire mid-video.
#
# A PC cannot run the rig while truly asleep, so while the rig is up it holds the machine awake
# (SetThreadExecutionState). It therefore does not sleep while locked+running — it runs the rig
# instead. The moment dad unlocks, the rig is torn down and normal power behaviour resumes.
#
# (Chrome Remote Desktop unlocks the session to drive it, so a remote dad reads as "present" too.
#  Claude Code remote-control does not unlock, so agent work leaves the rig running — correct.)

$POLL = 4
$RIG  = "C:\Users\admin\toyota-sms-start\rig"

Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Power { [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags); }
'@
# NB: write 0x80000000 as decimal — PowerShell parses the hex literal as a signed Int32
# (-2147483648), which then fails to cast to [uint32] and breaks every wake-lock call.
$ES_CONTINUOUS = [uint32]2147483648; $ES_SYSTEM_REQUIRED = [uint32]1

# Locked when the secure lock/logon screen (LogonUI) is up, OR a secure screensaver is running
# (ScreenSaverIsSecure=1 means that screensaver has locked the session). Covers Win+L AND the
# 10-minute auto-lock.
function Test-Locked {
    if (Get-Process LogonUI -ErrorAction SilentlyContinue) { return $true }
    if (Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match 'scrnsave' -or ($_.Path -and $_.Path.ToLower().EndsWith('.scr')) }) { return $true }
    return $false
}

"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') watcher started (lock-driven)" | Out-File "$RIG\watcher.log" -Append -Encoding utf8

# Sync the rig to the current lock state on startup (so state can't drift from reality).
if (Test-Locked) {
    [void][Power]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED)
    powershell -NoProfile -ExecutionPolicy Bypass -File "$RIG\rig-up.ps1"
    $rigUp = $true
} else {
    powershell -NoProfile -ExecutionPolicy Bypass -File "$RIG\rig-down.ps1"
    $rigUp = $false
}

while ($true) {
    $locked = Test-Locked
    if ($rigUp) {
        [void][Power]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED)  # keep awake
        if (-not $locked) {
            "$(Get-Date -Format 'HH:mm:ss') UNLOCKED -> rig DOWN" | Out-File "$RIG\watcher.log" -Append -Encoding utf8
            powershell -NoProfile -ExecutionPolicy Bypass -File "$RIG\rig-down.ps1"
            [void][Power]::SetThreadExecutionState($ES_CONTINUOUS)  # release wake lock
            $rigUp = $false
        }
    } else {
        if ($locked) {
            "$(Get-Date -Format 'HH:mm:ss') LOCKED -> rig UP" | Out-File "$RIG\watcher.log" -Append -Encoding utf8
            [void][Power]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED)
            powershell -NoProfile -ExecutionPolicy Bypass -File "$RIG\rig-up.ps1"
            $rigUp = $true
        }
    }
    Start-Sleep -Seconds $POLL
}
