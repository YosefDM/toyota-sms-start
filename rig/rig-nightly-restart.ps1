# rig-nightly-restart.ps1 — once a day (Task Scheduler, ~4AM) cycle the whole rig from scratch.
#
# WHY: on this 8GB box the emulator degrades over days — uiautomator dumps creep from ~2s to 20-30s,
# commit climbs into the pagefile, and the memory reaper starts killing background work. That is what
# caused the 2026-12 outage. A clean nightly teardown + bring-up sheds all of it before it bites.
#
# Only acts while the PC is LOCKED (dad is away and the rig is up). If UNLOCKED the rig is already
# down by the lock-watcher's design, so there is nothing to restart and we skip — we must never spin
# the emulator up on a PC dad is actively using. The lock-watcher won't fight this: it only reacts to
# lock-state TRANSITIONS, and rig-up/rig-down are idempotent, so a cycle under a steady lock is safe.
$RIG = "C:\Users\admin\toyota-sms-start\rig"
$log = "$RIG\nightly-restart.log"
function Log($m){ "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" | Out-File $log -Append -Encoding utf8 }

function Test-Locked {
    if (Get-Process LogonUI -ErrorAction SilentlyContinue) { return $true }
    if (Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match 'scrnsave' -or ($_.Path -and $_.Path.ToLower().EndsWith('.scr')) }) { return $true }
    return $false
}

if (-not (Test-Locked)) { Log "unlocked -> rig already down, skip nightly restart"; exit 0 }

Log "=== nightly restart: PC locked, cycling rig ==="
powershell -NoProfile -ExecutionPolicy Bypass -File "$RIG\rig-down.ps1"
Start-Sleep 10
powershell -NoProfile -ExecutionPolicy Bypass -File "$RIG\rig-up.ps1"
Log "=== nightly restart done ==="
