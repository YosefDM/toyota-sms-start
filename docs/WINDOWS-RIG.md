# WINDOWS-RIG — running the rig on an 8 GB Windows 10 office PC

This is the second production host for the Toyota SMS rig (the first was the GCP VM in
`PRODUCTION.md`). It is a **constrained, remotely-controlled Windows 10 desktop**, and almost every
step here is a wall we hit and the fix. Written 2026-12-06.

## The host (and why it's hard)

- **Intel i5-4590 (4 cores, 2014), 8 GB RAM, 500 GB HDD (no SSD), Intel HD 4600 iGPU.**
- **Headless / remotely controlled** (Chrome Remote Desktop + Claude Code remote-control). This is
  the single most important fact — see the GPU rule below.
- Windows 10 Pro 19045. Elevated (admin) shell. Standalone (WORKGROUP, no domain).
- Network: **behind a Kaspersky content filter** that silently **resets TLS to the owner's own
  domains** (tabulasms.com, smspilot.app) while letting the rest of the web through. This wrecks
  local testing of the public URL — see the Cloudflare section.

## ⛔ GPU: NEVER use `-gpu host` (or `auto`) on this box

Using `-gpu host` **froze the entire PC hard** (dirty hang, "unexpected shutdown"), and because it's
remote-controlled with nobody physically there, it stayed frozen **for 10 days** until someone power-
cycled it. On a machine whose display/GPU is already driving a remote session, the emulator grabbing
the GPU deadlocks the display pipeline and takes the whole box down — it kills your control link too,
so you can't even recover. **Always `-gpu swiftshader_indirect` (software).** It's slower but it can
never freeze the host or the remote session.

## The 8 GB RAM bind — the core problem and the solution

The Toyota app (OneApp, a heavy Flutter app on Android 15) needs ~2.5–3 GB **inside** the guest to
even reach login. Windows idles at ~3 GB. On 8 GB there is no split that satisfies both:

- **6 GB guest** (the GCP value) → host at 0.1 GB free, Windows starts killing processes.
- **4 GB guest** → app launches but host is reaped (Claude Code's low-memory guard kills background
  shells; qemu commits the full `-memory` as charge).
- **3 GB guest** → host is safe but the app **wedges in a permanent ANR** (not enough for the app).

**What made it fit (all four together):**
1. **Lower the emulator resolution** to `720x1280 @ 320 dpi` (config.ini `hw.lcd.width/height/density`).
   Software-GPU render cost scales with pixel count; 720×1280 is ~3× cheaper than 1080×2400, which is
   what stops the app ANR-ing. Install the app **base + arm64_v8a only** (skip the `xxhdpi` density
   split) so it renders at any density.
2. **3 GB guest** (`-memory 3072`, `hw.ramSize=3072`) — host-safe.
3. **Free RAM inside the guest**: as root, `pm disable-user --user 0 <pkg>` the apps the rig never
   needs (Chrome, YouTube, Photos, Maps, Gmail, Docs, Calendar, …; **keep** `com.google.android.gms`
   for FCM). Frees ~200 MB → enough to tip the app from "wedged" to "reaches login".
4. **Slim Windows**: disable SysMain, DiagTrack, Xbox services, Fax, WMPNetworkSvc, etc. (**re-enable
   Spooler + WSearch + WpnService** — the owner prints/searches). Frees ~0.5 GB.

Net: Windows ~3 GB + guest 3 GB + server/frida/cloudflared ~0.3 GB ≈ 6.3 GB, fits with headroom —
**as long as the Claude Code agent isn't also running**. During interactive setup the agent's own
footprint tips it over, so **pause the emulator when you only need to test the server/tunnel** (the
emulator is only needed to actually tap a command).

## Windows Defender — exclude everything or it's unusable

Real-time scanning of the emulator's disk I/O and the frida/python modules made **`import frida` take
40+ seconds** and every adb/screencap crawl. Fix (persists):
```
Add-MpPreference -ExclusionPath '%LOCALAPPDATA%\Android\Sdk', 'C:\Users\admin\.android', 'C:\Users\admin\toyota-sms-start'
Add-MpPreference -ExclusionProcess 'qemu-system-x86_64-headless.exe','adb.exe','python.exe'
```
After this, `import frida` dropped to 0.1 s. This is the difference between "unusable" and "workable".

## Host toolchain (Windows specifics)

- **Android SDK cmdline-tools** `commandlinetools-win-16111833`. The newer `sdkmanager` wants **slash**
  package paths (`system-images/android-35/google_apis_playstore/x86_64`), **not** semicolons — the
  semicolon form silently splits into bogus package names and installs nothing (exit 0, no files).
- **AEHD** (Android Emulator Hypervisor Driver) is **not** in this sdkmanager channel — get it from
  `github.com/google/android-emulator-hypervisor-driver/releases` and run `silent_install.bat` as
  admin. Confirm with `emulator -accel-check`. (Hyper-V stays OFF; VT-x ON.)
- JDK: Temurin 17. Python 3.12 (real install, not the Store stub). Node (for frida-java-bridge).

## Frida on Windows / frida 17

- **frida 17 removed the global `Java` bridge** from `create_script`. Two options: use the `frida`
  **CLI** (`-l script.js`, auto-injects the bridge) held open, OR — what we do — **compile** the
  script with `frida-compile` after `npm install frida-java-bridge` and prepend
  `import Java from 'frida-java-bridge'; globalThis.Java = Java;`. The compiled bundle loads via the
  Python bindings fine.
- **Spawn gating, not `device.spawn`**: on this slow box `device.spawn()` throws
  "unexpectedly timed out while waiting for app to launch". Use `enable_spawn_gating()`, trigger the
  launch with `monkey`, catch the pending spawn, attach, load, resume. We control the wait.
  See `scripts/host/run_frida.py`.
- **Addressing the device**: `frida -U` hangs on Windows (USB enumeration); always use the explicit
  serial (`-D emulator-5554` / `get_device('emulator-5554')`).

## adb / Git Bash gotchas

- **MSYS path conversion** mangles on-device paths: `/sdcard/ui.xml` → `/Files/Git/sdcard/...`. Set
  `export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*"` for every adb command that names a device path.
- **Screenshots must be binary-safe**: `adb exec-out screencap -p > file.png` works in **Git Bash**
  (`>` is byte-clean) but **corrupts the PNG in PowerShell** (`>` adds a BOM / CRLF-translates).
- First unlock after boot is `strongAuthRequired` → the secure keyguard bouncer **rejects
  `input text`**. Enter the PIN with **hardware keycodes**: `input keyevent 7 7 7 7` (KEYCODE_0 ×4)
  then `66` (ENTER). `wm dismiss-keyguard` first to raise the bouncer.

## The 3.6.1 root-detection bypass (`toyota_bypass.js`)

3.6.1 re-ran R8, so the 3.6.0 names (`vs.g`, `ws.*`) were gone. 3.6.1 kept **readable** names for the
security package, so no jadx needed this time — found live via Frida reflection:
- Top-level checker interface **`xs.b`** (3 booleans `a()/b()/c()` — same shape as 3.6.0's `vs.b`),
  sole impl **`xs.g`**. `a()` = isDeviceSecure (PIN) → **leave alone**; **`b()`/`c()` → false**.
- Package is `com.toyota.oneapp.features.security.monitor.*`; `DeviceIntegrityMonitorImpl` kept its
  real name. Command resource-ids (`remote_*_button`) are **unchanged** from 3.5.0/3.6.0 — the server
  needed zero changes.
- Also block ALL process-death paths (`System.exit`, `Runtime.exit/halt`, `Process.killProcess/
  sendSignal`) so a missed check can't nuke the app while you introspect.

## Driving the login (headless, FLAG_SECURE, Gboard)

- **ForgeRock login screens set `FLAG_SECURE`** → `screencap` returns a black 15 KB frame. Strip it
  with frida: `Java.choose('android.app.Activity', ...)` → `act.getWindow().clearFlags(0x2000)` on the
  UI thread, then screencap works. (`scripts/frida/unsecure.src.js`.)
- **`input text` into form fields is unreliable** here: the laggy UI doubles characters and Gboard's
  "Using Google Translate" popup hijacks input. **Set fields with frida instead**:
  `EditText.setText(CharSequence, BufferType.EDITABLE)` via `Java.choose('android.widget.EditText')`.
  100% reliable, no keyboard. (`scripts/frida/setfield.src.js`.)
- `settings put global hide_error_dialogs 1` to stop ANR popups blocking the splash grind.
- **OTP is SMS to the owner's phone** (new-device verification; "Remember this device" + "Keep me
  signed in" both ticked to minimise re-auth). This step **needs the human** — the code is not email.
  Email (`Your Toyota app Verification Code` to the owner's inbox) is read-access-available but Toyota
  used SMS for the new-device step.

## Public URL — Cloudflare Tunnel

- Server: `uvicorn app:app --host 127.0.0.1 --port 8080` (see `server/run_server.py`, which loads
  `.env` since the app reads `os.environ` with no dotenv).
- Tunnel: a **remotely-managed** cloudflared tunnel, run with `--token`. Add the public hostname in
  the **Cloudflare dashboard → Networks → Tunnels → [tunnel] → Routes → Add route → Published
  application** (subdomain `rig`, domain `smspilot.app`, service **`http://localhost:8080`**).
- **THE BIG TESTING TRAP**: this office network's Kaspersky resets TLS to the owner's domains, and the
  public web proxies used to test externally (codetabs, allorigins) returned **contradictory** errors
  (reset / 521 / 522 / 523). Hours were lost "diagnosing" a tunnel that **was working the whole time**.
  **Ground truth = open the URL in a normal browser off the office network.** `https://rig.smspilot.app/`
  returning `{"detail":"Not Found"}` (FastAPI's 404) = the whole path works. Do that test FIRST.
- `PUBLIC_URL` in `.env` must match the TextGrid `smsUrl` **byte-for-byte** (it's in the signed
  payload). Current: `https://rig.smspilot.app/sms`.

## TextGrid

- Twilio-compatible REST API at `https://api.textgrid.com/2010-04-01/Accounts/{SID}/...`, HTTP Basic
  `base64(SID:token)`. SID has special chars → `urllib.parse.quote(sid, safe='')` in the path.
- Update a number's webhook: `POST .../IncomingPhoneNumbers/{PhoneNumberSID}.json` with
  `SmsUrl=...&VoiceUrl=...`. The rig number is `+18457128867` (sid `XrsGakwJNYYH1leJWijGCg==`), now
  pointed at `https://rig.smspilot.app/{sms,voice}`.

## Resume checklist (after a reboot, until the supervisor is installed)

1. Boot emulator: `-avd toyota_test -no-snapshot -writable-system -gpu swiftshader_indirect
   -no-window -cores 4 -memory 3072 -no-audio`. Wait for `sys.boot_completed`.
2. `adb shell su -c 'setenforce 0'`; start frida-server; `svc power stayon true`;
   `settings put global hide_error_dialogs 1`.
3. Unlock: `input keyevent 224; wm dismiss-keyguard; input keyevent 7 7 7 7; input keyevent 66`.
4. Launch bypass: `python scripts/host/run_frida.py emulator-5554 scripts/frida/toyota_bypass.bundle.js`.
   App should reach `OADashboardActivity`, already logged in (session persists on the data partition).
   If signed out: re-drive login with frida setText for email/password (OTP needs the owner).
5. Start server (`server/run_server.py`) and cloudflared (fresh tunnel token). Browser-test
   `https://rig.smspilot.app/`.

## Remote-start Caution sheet (the "no confirmation in 25s" cause)

OneApp's **remote START** (and remote climate) raises a one-time **"Caution" safety bottom-sheet** that
must be CONFIRMED before the command is sent. Until confirmed, the long-press just opens the modal and
sends nothing — which silently swallowed START, and the reply came back *"no confirmation within 25s."*
Hard-won gotchas (fix is `_caution_present` + `_dismiss_caution_dialog` in `server/toyota_control.py`):

- The sheet has **no resource-ids** — match it by its warning **text** ("Caution" / "safe, ventilated").
  Do NOT also require finding a "Continue" button to detect it (see next point) — that made detection
  return False and the modal blocked every command after it.
- On the 720×1280 screen the sheet is **taller than the viewport**: only **Cancel** is visible, and
  **Continue sits BELOW Cancel, off the bottom of the sheet** — it is absent from the `uiautomator dump`
  until you **scroll the sheet up**. Tapping the bottom button blind hits **Cancel** and aborts the start.
- So the handler: detect by text → tick "Do not show this message again" (it does **not** reliably
  persist, so keep handling it every time) → **scroll the sheet up until `Continue` is in the dump → tap
  Continue (never Cancel)**.
- Downstream, a start the car refuses as unsecured (`[D1]`, doors unlocked) is caught by
  `AUTO_LOCK_RETRY` in `server/app.py` (`_command_reply`): it locks the car and starts once more.

## STATUS parked location

`format_status` appends `Location: <address>` from `_read_parked_location`, which taps the **Find** tab
and reads the text node right after "Last Parked Location" (the address has no resource-id). Two musts:
needs device location on (`settings put secure location_mode 3`, set per boot in `rig-up.ps1`), and it
**returns to the dashboard in a `finally`** — leaving the app on the Find tab breaks the next command's
`ensure_on_advanced_remote` (the Remote/Status tabs exist only on the Home screen).

## Lifecycle — lock-based watcher (`rig\rig-watcher.ps1`)

The PC is the owner's father's and he occasionally uses it, so the rig must stay out of his way. Signal:
**the Windows session being LOCKED = he's away.** `rig\rig-watcher.ps1` (Scheduled Task **ToyotaRigWatcher**,
at logon):

- LOCKED → `rig-up.ps1` (emulator → device setup → unlock keyguard → frida bypass → server → cloudflared)
  and **hold the PC awake** (`SetThreadExecutionState`). UNLOCKED → `rig-down.ps1` (graceful `adb emu
  kill` + stop qemu/cloudflared/our python) so his PC is fully responsive.
- Lock detected via the **LogonUI** process OR a running **secure screensaver** (`scrnsave`). Auto-lock
  was already on (10-min secure screensaver) so "walks away" → auto-locks → rig comes up untended.
- **Lock, not keyboard/mouse idle**, on purpose: a silent video call leaves input idle but the session
  UNLOCKED, so the rig correctly stays down and doesn't fire up the emulator mid-meeting.
- **Sleep is OFF** (`powercfg standby-timeout-ac 0`): a sleeping PC can't run the rig and can't be woken
  by an SMS. The watcher is what keeps it awake, and only while the rig is up.
- `rig-up.ps1` / `rig-down.ps1` / `rig-watcher.ps1` all launch via **`Start-Process`** (detached) so the
  Claude Code memory-reaper doesn't kill them, and use Windows paths (not `$HOME`).
- **frida-server has no Magisk boot module**, so `rig-up.ps1` starts it by hand every boot AND verifies
  it with `pidof` (retry up to 5x): a single `nohup` right after boot can lose the race with su/SELinux
  init and silently never come up. This is what forced a manual frida start during the 2026-12 recovery.

## Nightly restart (`rig\rig-nightly-restart.ps1`, Scheduled Task **ToyotaRigNightlyRestart**, 4AM)

On this 8GB box the emulator **degrades over days** — `uiautomator dump` creeps from ~2s to 20-30s,
commit climbs into the pagefile, and the memory reaper starts killing background work. That caused the
2026-12 outage. The nightly task does a clean `rig-down` + `rig-up` at 4AM to shed it, but **only while
the PC is LOCKED** (if unlocked the rig is already down and there is nothing to restart — never spin the
emulator up on a PC the owner is using). The lock-watcher doesn't fight it: it only reacts to lock-state
*transitions*, and rig-up/rig-down are idempotent, so a cycle under a steady lock is safe.

## SMS reply wording

Replies read as **terse system messages**, not a chatty assistant — "Vehicle was unsecured; auto-locked,
then started: …" not "I locked it and started it". No first person. **Avoid em-dashes in replies**: one
`—` forces the whole SMS to UCS-2, cutting a segment from 160 chars to 70.

## Auto-restart after shutoff ([40] handling)

A successful START schedules ONE pre-warm restart ~10.5 min later (extends the run one cycle). If by
then the owner has **gotten in and driven off** (or remote climate is already on), Toyota refuses with
`[40]` ("...while the vehicle is in motion or remote climate is on..."). The pre-warm is then moot and
unrequested, so the auto-restart path (`_auto_restart_after_shutoff` in `app.py`, via
`tc.refused_as_in_motion`) **drops it silently** instead of texting a refusal. A human-sent START still
reports `[40]` normally. (Before this, driving off after each start spammed repeated `[40]` texts.)

## Still TODO for full production

- Auto-login + BIOS "restore on power loss" (manual, at the machine) so the rig survives a cold boot /
  power cut fully untended.
- **App permission nags** ("Background Location") can block navigation after a *fresh* app launch until
  "Don't ask me again" is tapped. Permanently dismissed during the 2026-12 recovery, so relaunches
  (incl. the nightly restart) no longer show it — but it is not yet auto-dismissed in navigation code,
  so a future app update that re-raises it would need a manual clear.
