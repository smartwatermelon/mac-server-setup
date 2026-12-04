# tcc-launcher (experiment, option B)

Proof of concept from `docs/plans/2026-12-02-stable-sign-python.md`. Nothing
here is deployed by any setup script. The repo has no `experiments/`
directory yet, so this is the first one. The test is
`tests/tcc-launcher.bats`, because CI runs `bats --recursive tests`.

## What it is

`tcc-launcher /abs/path/program [args...]` spawns the program with
`posix_spawn` and waits. It forwards TERM, INT and HUP to the child. It
exits with the child's status, or 128 plus the signal if a signal killed
the child. It uses no shell, no PATH search, no files and no network. It
does not disclaim responsibility.

Why spawn and not exec: an exec replaces the launcher with the interpreter.
The grant would then sit on the interpreter again. Spawn keeps the launcher
as the parent. The theory is that TCC then treats the launcher as the
"responsible process" for the child's file access. That is what happened in
TILSIT's network-volume case. A grant on a fixed-path launcher would then
survive `brew upgrade`.

## Unproven

- Behaviour across an actual `brew upgrade` of python@3.12, a reboot, and a
  rebuild of the launcher. See Result below for what is proven.
- An ad hoc signature gives a requirement of `cdhash H"..."`. The grant
  survives python upgrades but NOT a rebuild of the launcher. Never rebuild
  after granting. Signing with a keychain identity is an open decision in
  the plan; this experiment does not settle it.

## Build (any Mac, installs nothing)

```bash
bash experiments/tcc-launcher/build.sh /some/build/dir
bats tests/tcc-launcher.bats
```

## Proof procedure (owner, on MIMOLETTE, about 10 minutes)

Use Terminal on the server. `<PORT>` is the notes-mcp port, 18792. The
service code was not available to the author. The owner found the port and
the `/health` meaning when running step 1 (see Result). Do the steps in
order. Stop at the first FAIL and run the rollback (step 8).

### 1. Back up the plist, record the baseline

```bash
P=~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
cp -p "$P" "$P.bak.$(date +%Y%m%d-%H%M%S)"
plutil -p "$P"
tail -n 20 ~/.local/share/notes-mcp/server.log
lsof -nP -iTCP -sTCP:LISTEN | grep -i python
```

PASS: a backup file exists, `ProgramArguments` shows the venv `python`,
`-m`, `notes_mcp`, and there is no `Program` key. FAIL: a `Program` key
exists (it would override `ProgramArguments`); stop and report.

The port is 18792 (also in the `lsof` line and the plist). Then:

```bash
curl -s localhost:18792/health
```

`/health` returns JSON. The useful fields are `"database"` and `"notes"`.
The HTTP status is not the signal: it is 503 whenever Notes.app is not
open. PASS: `"database":"ok"`. In the steps below, read `"database"`
instead of the status code.

### 2. Build from the PR branch and install the launcher

```bash
mkdir -p ~/tcc-launcher-proof
git clone --branch claude/feat-stable-sign-python-13df8b4b https://github.com/smartwatermelon/mac-server-setup.git ~/tcc-launcher-proof/repo
bash ~/tcc-launcher-proof/repo/experiments/tcc-launcher/build.sh ~/tcc-launcher-proof/build
sudo install -d -o root -g wheel -m 755 /usr/local/libexec
sudo install -o root -g wheel -m 755 ~/tcc-launcher-proof/build/tcc-launcher /usr/local/libexec/tcc-launcher-notes-mcp
ls -l /usr/local/libexec/tcc-launcher-notes-mcp
codesign --verify --verbose /usr/local/libexec/tcc-launcher-notes-mcp
codesign -d -r- /usr/local/libexec/tcc-launcher-notes-mcp
```

PASS needs four things. The build prints
`Identifier=local.tcc-launcher.notes-mcp` and a `cdhash`. The installed file
is `root wheel -rwxr-xr-x`. Verify says `valid on disk`. The installed
`cdhash` equals the one the build printed. FAIL: no compiler (run
`xcode-select --install`), or a different cdhash.

### 3. Negative control 1: python's own Full Disk Access OFF

In System Settings, Privacy & Security, Full Disk Access, switch OFF (do
not delete) the entry for python. If none is listed, note that. Then:

```bash
launchctl kickstart -k gui/$(id -u)/com.andrewrich.notes-mcp
sleep 5
curl -s localhost:18792/health
tail -n 20 ~/.local/share/notes-mcp/server.log
```

PASS (the control works): `"database"` is not `ok`, or the log shows a
permission error on the Notes container. FAIL: still healthy. Then this
observation cannot detect a missing grant and the proof is void; stop.

### 4. Switch the service to the launcher (still not granted)

```bash
P=~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
plutil -insert ProgramArguments.0 -string /usr/local/libexec/tcc-launcher-notes-mcp "$P"
plutil -p "$P"
launchctl bootout gui/$(id -u)/com.andrewrich.notes-mcp
sleep 2
launchctl bootstrap gui/$(id -u) "$P"
sleep 5
curl -s localhost:18792/health
ps -axo pid,ppid,command | grep -E 'tcc-launcher|notes_mcp' | grep -v grep
```

PASS needs three things. `ProgramArguments` is now
`[launcher, python, -m, notes_mcp]`. In `ps`, the python line has a ppid
equal to the launcher's pid. `/health` still fails (control 2: the launcher
alone gives nothing). FAIL: `"database"` is `ok`, so another grant covers it
and the result is void. Also FAIL: `ps` shows no launcher parent.

### 5. Grant Full Disk Access to the launcher only

In System Settings, Privacy & Security, Full Disk Access, click `+`. In the
file picker press Cmd+Shift+G and enter `/usr/local/libexec`. Select
`tcc-launcher-notes-mcp` and switch it ON. Leave python's entry OFF.

```bash
launchctl kickstart -k gui/$(id -u)/com.andrewrich.notes-mcp
sleep 5
curl -s localhost:18792/health
tail -n 20 ~/.local/share/notes-mcp/server.log
```

PASS: `"database":"ok"` with python's entry OFF. This is the
core result: Full Disk Access attributes to the launcher. FAIL: still
failing. The theory does not hold for Full Disk Access; run the rollback
and report.

### 6. Simulated upgrade

A Homebrew upgrade gives the interpreter a new Cellar path and a new
cdhash. This step runs a throwaway job through the launcher with an
interpreter the launcher has never run. It assumes that the only thing an
upgrade changes for TCC is the child's path and cdhash. This step tests that
assumption; a real upgrade is still needed to confirm it. It touches neither
the service nor its venv. Choose the interpreter:

```bash
ls /opt/homebrew/opt | grep '^python@'
```

Set `PY` to a full path that differs from the service's python. For
example, use `/opt/homebrew/opt/python@3.14/bin/python3.14`. If there is
none, use `/usr/bin/python3`.

```bash
PY=/usr/bin/python3
mkdir -p ~/tcc-launcher-proof/probe
cat > ~/tcc-launcher-proof/probe/probe.py <<'PYEOF'
import os
d = os.path.expanduser("~/Library/Group Containers/group.com.apple.notes")
print("OK", len(os.listdir(d)))
PYEOF
cat > ~/tcc-launcher-proof/probe/probe.plist <<PLEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>local.tcc-launcher.probe</string>
<key>ProgramArguments</key><array>
<string>/usr/local/libexec/tcc-launcher-notes-mcp</string>
<string>$PY</string>
<string>$HOME/tcc-launcher-proof/probe/probe.py</string>
</array>
<key>RunAtLoad</key><true/>
<key>StandardOutPath</key><string>$HOME/tcc-launcher-proof/probe/out.log</string>
<key>StandardErrorPath</key><string>$HOME/tcc-launcher-proof/probe/out.log</string>
</dict></plist>
PLEOF
log stream --predicate 'eventMessage CONTAINS "AUTHREQ"' > ~/tcc-launcher-proof/probe/authreq.log 2>&1 &
LOGPID=$!
launchctl bootstrap gui/$(id -u) ~/tcc-launcher-proof/probe/probe.plist
sleep 5
cat ~/tcc-launcher-proof/probe/out.log
cat ~/tcc-launcher-proof/probe/authreq.log
kill $LOGPID
launchctl bootout gui/$(id -u)/local.tcc-launcher.probe
curl -s localhost:18792/health
```

PASS: `out.log` shows `OK <number>` and no prompt appeared. Also,
`authreq.log` has no new line and `"database"` is still `ok`. FAIL: `PermissionError`, or a prompt
that names python.

Control for the probe: delete the launcher line from `probe.plist`, run
the `bootstrap`, `sleep`, `cat out.log` and `bootout` lines again. Expect
`PermissionError` (python itself is not granted). That shows the probe can
detect a missing grant.

### 7. Automation (Apple Events to Notes)

Not known in advance. The theory says the prompt names the launcher
(`tcc-launcher-notes-mcp`). If it names Python or osascript, Apple Events
are attributed to the sender. Then the launcher does not cover Automation.
Before the run, open System Settings, Privacy & Security, Automation. Switch
OFF any python or osascript entry for Notes. An old grant could hide the
result.

```bash
cat > ~/tcc-launcher-proof/probe/ae.plist <<PLEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>local.tcc-launcher.probe-ae</string>
<key>ProgramArguments</key><array>
<string>/usr/local/libexec/tcc-launcher-notes-mcp</string>
<string>/usr/bin/osascript</string>
<string>-e</string>
<string>tell application "Notes" to count notes</string>
</array>
<key>RunAtLoad</key><true/>
<key>StandardOutPath</key><string>$HOME/tcc-launcher-proof/probe/ae.log</string>
<key>StandardErrorPath</key><string>$HOME/tcc-launcher-proof/probe/ae.log</string>
</dict></plist>
PLEOF
launchctl bootstrap gui/$(id -u) ~/tcc-launcher-proof/probe/ae.plist
sleep 15
cat ~/tcc-launcher-proof/probe/ae.log
launchctl bootout gui/$(id -u)/local.tcc-launcher.probe-ae
```

Write down the name the dialog shows (screenshot it), then click Allow.
Run the same block once more. The first `cat` may show a timeout. PASS: the
dialog named the launcher, and the second run prints a number with no
dialog. PARTIAL: the dialog named another program. Record the name. The
service would need that program granted too. FAIL: no dialog and an error
such as `-1743`. Automation was denied earlier, so the result is unknown.

### 8. Rollback (one block)

```bash
launchctl bootout gui/$(id -u)/local.tcc-launcher.probe 2>/dev/null
launchctl bootout gui/$(id -u)/local.tcc-launcher.probe-ae 2>/dev/null
launchctl bootout gui/$(id -u)/com.andrewrich.notes-mcp
sleep 2
cp -p "$(ls -t ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist.bak.* | head -n 1)" ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
sudo rm /usr/local/libexec/tcc-launcher-notes-mcp
rm -rf ~/tcc-launcher-proof
plutil -p ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
```

Then in System Settings: switch python's Full Disk Access back ON, and
remove the launcher's Full Disk Access entry (select it, press `-`). If
step 7 granted one, also remove the launcher's Automation entry for Notes
(System Settings, Privacy & Security, Automation).
PASS: the plist shows the original `ProgramArguments` and `"database"` is
`ok` again. Leave `/usr/local/libexec` in place.

## Result (2026-12-02, MIMOLETTE)

The owner ran the procedure on MIMOLETTE on 2026-12-02 (PST).

- notes-mcp listens on 127.0.0.1:18792. `/health` returns JSON; the useful
  fields are `"database"` and `"notes"`. HTTP 503 appears whenever Notes.app
  is not open, so the status code is not the signal.
- Baseline: `"database":"ok"`, 687 notes, python3.12 Full Disk Access ON.
- Step 2: the launcher was built ad hoc. Identifier
  `local.tcc-launcher.notes-mcp`. cdhash
  `4dbbfd1c5a73bab21437b132994f58739352f76b`. Installed root:wheel 755 at
  `/usr/local/libexec/tcc-launcher-notes-mcp`.
- Step 3 (control): python3.12 Full Disk Access OFF, restart gives
  `"database":"unreachable: OperationalError"`.
- Step 4: launcher inserted as `ProgramArguments.0`; the launcher is the
  parent of python; still unreachable. `launchctl bootout` followed at once
  by `bootstrap` failed with "Bootstrap failed: 5: Input/output error"; a
  second bootstrap a little later worked. Steps 4 and 8 now have a
  `sleep 2` between them.
- Step 5: Full Disk Access granted to the launcher only gives
  `"database":"ok"`, 687 notes, with the python entry still OFF.
- Step 6: `/opt/homebrew/opt/python@3.14/bin/python3.14` listed the Notes
  group container. The launcher had never run it. Through the launcher:
  `OK 11`. Without the launcher: `PermissionError: [Errno 1] Operation not
  permitted`. No dialog.
- Step 7: osascript ran `tell application "Notes" to count notes` through
  the launcher. The Automation dialog named "tcc-launcher-notes-mcp". After
  Allow, a second run printed 699 with no dialog.
- Step 8: rollback NOT run. Owner decision: keep the service running
  through the launcher on MIMOLETTE (hand install) until the real
  implementation lands. Do not rebuild or replace the installed binary
  without re-granting, because the grant is on the cdhash.
- Still unproven: behaviour across an actual `brew upgrade` of python@3.12,
  a reboot, and a rebuild of the launcher.
