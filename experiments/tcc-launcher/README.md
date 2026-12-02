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

- Full Disk Access and Automation attribution to a parent launcher. Only
  network volumes were measured, on TILSIT. This procedure is the proof.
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

Use Terminal on the server. `<PORT>` is the notes-mcp port. The service code
was not available to the author, so confirm the port, what `/health`
tests, and the log wording in step 1. Do the steps in order. Stop at the
first FAIL and run the rollback (step 8).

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

Find `<PORT>` in the `lsof` line or the plist, then:

```bash
curl -s -o /dev/null -w '%{http_code}\n' localhost:<PORT>/health
```

PASS: `200` (it works today). Check what `/health` tests. If it only says
"running", use the log lines about Notes instead. Write down which line
shows the failure in step 3.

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
curl -s -o /dev/null -w '%{http_code}\n' localhost:<PORT>/health
tail -n 20 ~/.local/share/notes-mcp/server.log
```

PASS (the control works): `/health` is not `200`, or the log shows a
permission error on the Notes container. FAIL: still healthy. Then this
observation cannot detect a missing grant and the proof is void; stop.

### 4. Switch the service to the launcher (still not granted)

```bash
P=~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
plutil -insert ProgramArguments.0 -string /usr/local/libexec/tcc-launcher-notes-mcp "$P"
plutil -p "$P"
launchctl bootout gui/$(id -u)/com.andrewrich.notes-mcp
launchctl bootstrap gui/$(id -u) "$P"
sleep 5
curl -s -o /dev/null -w '%{http_code}\n' localhost:<PORT>/health
ps -axo pid,ppid,command | grep -E 'tcc-launcher|notes_mcp' | grep -v grep
```

PASS needs three things. `ProgramArguments` is now
`[launcher, python, -m, notes_mcp]`. In `ps`, the python line has a ppid
equal to the launcher's pid. `/health` still fails (control 2: the launcher
alone gives nothing). FAIL: `/health` is `200`, so another grant covers it
and the result is void. Also FAIL: `ps` shows no launcher parent.

### 5. Grant Full Disk Access to the launcher only

In System Settings, Privacy & Security, Full Disk Access, click `+`. In the
file picker press Cmd+Shift+G and enter `/usr/local/libexec`. Select
`tcc-launcher-notes-mcp` and switch it ON. Leave python's entry OFF.

```bash
launchctl kickstart -k gui/$(id -u)/com.andrewrich.notes-mcp
sleep 5
curl -s -o /dev/null -w '%{http_code}\n' localhost:<PORT>/health
tail -n 20 ~/.local/share/notes-mcp/server.log
```

PASS: `200` and no permission error, with python's entry OFF. This is the
core result: Full Disk Access attributes to the launcher. FAIL: still
failing. The theory does not hold for Full Disk Access; run the rollback
and report.

### 6. Simulated upgrade

A Homebrew upgrade gives the interpreter a new Cellar path and a new
cdhash. This step runs a throwaway job through the launcher with an
interpreter the launcher has never run. It is a fair stand-in because the
only thing an upgrade changes for TCC is the child's path and cdhash. It
touches neither the service nor its venv. Choose the interpreter:

```bash
ls /opt/homebrew/opt | grep '^python@'
```

Set `PY` to a full path that differs from the service's python. For
example, use `/opt/homebrew/opt/python@3.13/bin/python3.13`. If there is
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
curl -s -o /dev/null -w '%{http_code}\n' localhost:<PORT>/health
```

PASS: `out.log` shows `OK <number>`, no prompt appeared, `authreq.log` has
no new line, and `/health` is `200`. FAIL: `PermissionError`, or a prompt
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
cp -p "$(ls -t ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist.bak.* | head -n 1)" ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
sudo rm /usr/local/libexec/tcc-launcher-notes-mcp
rm -rf ~/tcc-launcher-proof
plutil -p ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist
```

Then in System Settings: switch python's Full Disk Access back ON, and
remove the launcher's Full Disk Access entry (select it, press `-`).
PASS: the plist shows the original `ProgramArguments` and `/health` is
`200` again. Leave `/usr/local/libexec` in place.
