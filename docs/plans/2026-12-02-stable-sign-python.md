# Stable privacy grants for a Python LaunchAgent (MIMOLETTE)

Date: 2026-12-02. Status: plan. Option B is proven for Full Disk Access and
Automation on MIMOLETTE (see "Proof result" below). The launcher is hand
installed there; the real implementation is not built.

## Problem

On MIMOLETTE the LaunchAgent `com.andrewrich.notes-mcp` runs
`~/.local/share/notes-mcp/.venv/bin/python -m notes_mcp`. The venv `python`
resolves through `/opt/homebrew/opt/python@3.12/bin/python3.12` into the
versioned Cellar. The service needs Full Disk Access (to read
`~/Library/Group Containers/group.com.apple.notes/`) and probably an
Automation grant for Notes. Both were clicked by hand on 2026-12-01. The
next `python@3.12` upgrade changes the path and code hash, and the grants
stop matching. Request: "apply stable-sign to python as well".

## What stable-sign does today

- `app-setup/templates/stable-sign.sh:97-101`: three targets (`podman`,
  `coreutils`, `bash`), a fixed list shared by every host that deploys it.
- It mirrors `opt/<formula>/bin/` and `libexec/` into
  `/usr/local/stable/<formula>/` (`:288-293`). It re-signs only the named
  binaries with a self-signed identity and the identifier
  `local.<host>.stable.<bin>` (`:302`).
- `scripts/server/setup-auto-updates.sh:214-224` runs it after TILSIT's
  daily brew upgrade. `setup_stable_sign` (`:317-374`) deploys it and
  creates the identity in the System keychain (`stable-sign.sh:216`).
- Measured on TILSIT, network-volume service only
  (`docs/components/stable-signing.md:76-99`): a self-signed identity with
  a fixed identifier, at a fixed path, stops the re-prompts. The stored
  requirement becomes `identifier "<id>" and certificate root = H"<sha1>"`
  (`:95`). A copy at a new path prompts again.

## Findings

### 1. Does it work for Full Disk Access and Automation?

**Proven for option B on MIMOLETTE, 2026-12-02** (see "Proof result"). The
text below is the state before that run.

- Every TILSIT measurement used `kTCCServiceSystemPolicyNetworkVolumes`
  (`stable-signing.md:78-90`). The Full Disk Access mention in
  `stable-sign.sh:8-9` is an assertion, not a measurement.
- "The FDA entry does nothing" (`stable-signing.md:69-74`, `:209-210`) has
  two reasons. Full Disk Access does not cover network volumes on Tahoe, so
  it was the wrong service for that need. Also, the entry was added through
  the `/opt/homebrew/bin` symlink, and TCC stored the resolved Cellar path.
  Neither reason applies to the Notes container: Full Disk Access is the
  right service there. The second reason is the same failure this plan
  must avoid.
- An ad hoc signature gives only `cdhash H"..."`, even with a fixed
  `--identifier` (measured: `codesign -f -s - --identifier ...` on a
  scratch binary). So a stable requirement needs a certificate. TILSIT
  shows an untrusted self-signed certificate works
  (`stable-signing.md:153-157`) for that one service. A self-signed
  certificate is its own root and leaf.
- Automation grants cannot be added in System Settings. They come only from
  a prompt that someone answers, so any change to the client needs one
  attended click.

### 2. Which binary does TCC see, and what to sign

Measured on ASIAGO with python@3.14 (same Homebrew layout; MIMOLETTE's
3.12 is not checked):

- `bin/python3.14` is a symlink to
  `Frameworks/Python.framework/Versions/3.14/bin/python3.14`. That file is a
  34 KB launcher that calls `posix_spawn` and sets `__PYVENV_LAUNCHER__`
  (strings and `nm -u`).
- A venv `python` ran as the image
  `.../Cellar/python@3.14/3.14.10/.../Python.app/Contents/MacOS/Python`
  (`proc_pidpath` of its own pid). So the launcher replaces itself (exec),
  and the Cellar `Python.app` binary is the process. That matches the TCC
  rows from the other Mac's audit.
- `Python.app` loads the framework by an absolute Cellar install name
  (`otool -L`). Extensions link absolute `opt/` paths (`_ssl` →
  `opt/openssl@4`). All files are ad hoc signed and have no hardened
  runtime (`flags=0x2(adhoc)`).
- For a job that launchd starts, the job's process is the responsible
  process. On TILSIT, the first non-Apple binary below the LaunchAgent was
  responsible, and its children inherited
  (`stable-signing.md:29-40`; the `gtimeout` row at `:90`).
- A test launcher compiled in the scratch directory that **spawns and
  waits** (it does not exec) stayed the parent. The child's image was the
  Cellar `Python.app`, `sys.prefix` was the venv, and the exit status
  passed through. This proves parent and child images only. It does not
  prove TCC attribution.

So adding `python@3.12:python3.12` to `STABLE_TARGETS` cannot work.
`bin/python3.12` is a relative symlink into `../Frameworks`, which the
mirror does not copy, so the `-f` test at `stable-sign.sh:298` fails. A
mirrored launcher would also exec the Cellar `Python.app`.

### 3. Running it on MIMOLETTE

MIMOLETTE is built from the separate repo `smartwatermelon/mac-dev-server-setup`
(`config/config.conf:4` `SERVER_NAME=MIMOLETTE`). Its
`scripts/server/setup-auto-updates.sh` writes a 04:30 LaunchDaemon,
`com.<host>.brew-upgrade`, with no stable-sign hook. The dotfiles
`updates` job (`com.andrewrich.updates`, 03:55) may also run there. Which
of the two runs on MIMOLETTE is not checked. The owner can check with:

```bash
ls /Library/LaunchDaemons/ ~/Library/LaunchAgents/ | grep -E 'brew-upgrade|updates'
```

Option B below needs no hook after an upgrade, so this matters only for A.
Questions 4 and 5 are answered by the verification procedure and by
implementation step 6.

## Options

| | Grant survives upgrade | Python security updates | Complexity | Silent breakage |
| --- | --- | --- | --- | --- |
| **A** Mirror and re-sign the whole framework under `/usr/local/stable/python@3.12/` | Yes, if re-signed after each upgrade | Yes, after each re-sync | High: rewrite install names, re-sign every Mach-O, re-point `pyvenv.cfg` and the venv symlinks, add a hook on MIMOLETTE | A missed re-sync runs a stale or broken interpreter; extension modules that `brew cleanup` deletes |
| **B** Signed spawn-and-wait launcher at a fixed path, as the LaunchAgent program | Yes, if responsibility works as on TILSIT; nothing changes on upgrade | Yes, Homebrew as now | Low: about 40 lines of C and an install step | Attribution unproven for these two services; a rebuild of the launcher needs a re-grant |
| **C** Minimal `.app` wrapper that spawns Python | Same as B | Yes | Medium: B plus a bundle, Info.plist and bundle signing | Same as B; bundle-ID keying is not measured |
| **D** `brew pin python@3.12` | Yes | **No** | Trivial | No security fixes; the pin is easy to forget |
| **E** uv standalone Python at a fixed path, re-signed once | Yes, until updated | Only by hand; each update moves the path | Medium | Unpatched Python; a new uv path breaks the grant |

A plain `exec` launcher does not work: the exec replaces it with
`Python.app`. Starting the job with `/bin/bash` (which already has Full
Disk Access on MIMOLETTE) also does not work: by the TILSIT rule, Python
would become the responsible process.

## Recommendation

**B: a spawn-and-wait launcher.** It moves the grant off the interpreter,
so `python@3.12` upgrades change nothing that TCC keys on, and Python
still gets Homebrew updates. MIMOLETTE needs no post-upgrade hook, and
TILSIT's `STABLE_TARGETS` stays as it is. It reuses the mechanism TILSIT
measured (a parent binary responsible for its children). The cost:
attribution is unproven for Full Disk Access and Automation, so the
verification procedure must pass first.

## Open decisions for the owner

1. **Do we sign the launcher with a new identity in MIMOLETTE's System
   keychain, or keep it ad hoc?**
   - Identity: rebuilds keep the grant. Risk: it changes the keychain (back
     up the keychain first), and the certificate expires in 10 years.
   - Ad hoc, built once and never rebuilt: no keychain change. Risk: any
     rebuild (new compiler, code fix) changes the cdhash and needs one
     attended re-grant.
2. **Which repo holds the launcher?**
   - `mac-server-setup`: it sits next to stable-sign. Risk: this repo is
     TILSIT's, so MIMOLETTE would depend on it.
   - `mac-dev-server-setup`: it is MIMOLETTE's setup repo. Risk: the
     signing knowledge is split across two repos.
   - The notes-mcp repo: it sits with its plist. Risk: the next service
     with the same need copies it.
3. **Do we pin `python@3.12` until B is proven?** Yes: no surprise prompt.
   Risk: no Python security fixes meanwhile. No: risk of an unnoticed
   outage if an upgrade lands first.
4. **Where does the alert go: ntfy (with a tap-through link) or email?**
   The risk is one more channel to watch.

## Implementation steps (assuming decision 2 = this repo)

1. `app-setup/templates/stable-launch.c`: spawn `argv[1..]` (an absolute
   path is required), forward TERM/INT/HUP, and exit with the child's
   status. Do not exec.
2. `app-setup/stable-launch-setup.sh`: build with `/usr/bin/cc` into
   `/usr/local/stable/launchers/notes-mcp-launch` (owner admin, mode 755).
   Sign per decision 1 with the identifier `local.<host>.stable.notes-mcp-launch`.
   Store the source hash and rebuild only when it changes. Print
   `codesign -d -r-`.
3. `tests/stable-launch.bats`: compile the real launcher in a temp dir.
   Test exit-status passthrough, signal forwarding, that the child's parent
   is the launcher, and that a second setup run does not rebuild. Mock
   `codesign`.
4. `docs/components/stable-signing.md`: add a section "Interpreters
   (Python)" with an anchor for the alert link. Add the new files to the
   Stable Signing list in `CLAUDE.md`.
5. notes-mcp (repo to be found): the plist `ProgramArguments` becomes
   `[launcher, venv python, -m, notes_mcp]`. Change `/health` to test the
   real access (list the Notes group container, plus one Apple Event if the
   service uses them). Today it reports "interpreter moved", which under B
   is true on every upgrade.
6. The check: a LaunchAgent probes `/health` every 15 minutes. After 1 hour
   of continuous failure it sends one page: "Notes MCP on MIMOLETTE cannot
   read Notes; its privacy grant is probably lost. Go here to investigate:
   <doc anchor>". It sends "recovered" only after a page.

## Verification procedure (owner, on MIMOLETTE, at the screen or over Screen Sharing)

Every step changes state. Run them yourself.

1. In a second window, watch for prompts:
   `log stream --predicate 'eventMessage CONTAINS "AUTHREQ"'`.
2. Install the launcher (step 2) and the new plist, then run
   `launchctl bootout gui/$(id -u)/com.andrewrich.notes-mcp` and
   `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.andrewrich.notes-mcp.plist`.
3. Add the launcher path to Full Disk Access by hand. Answer the Automation
   prompt once. Check that `curl -s localhost:<port>/health` returns 200.
4. Record `codesign -d -r- /usr/local/stable/launchers/notes-mcp-launch`.
5. Simulate an upgrade: copy `Python.app` to a scratch path. Re-sign the
   copy ad hoc with a different identifier, so it has a new path and a new
   cdhash. Run `<launcher> <copy>/Contents/MacOS/Python -I probe.py`, where
   the probe lists the Notes container. Expect success and no new
   `AUTHREQ` line.
6. Negative control: run the same copy without the launcher. Expect a
   denial, or a prompt that you answer "Don't Allow". This proves that the
   probe detects a missing grant.
7. With option 1 = identity: run setup with `--force` and restart the job.
   The step 4 output must not change, and `/health` must return 200 with no
   prompt.

## Proof result (2026-12-02, MIMOLETTE)

The owner ran `experiments/tcc-launcher/README.md` on MIMOLETTE. Details are
in its "Result" section.

- Full Disk Access granted to the ad hoc launcher only made notes-mcp read
  Notes (`"database":"ok"`, 687 notes) with python3.12's own entry OFF.
  With python OFF and no launcher grant it was unreachable (control).
- A python@3.14 the launcher had never run listed the Notes group container
  through the launcher (`OK 11`) and failed without it (`PermissionError`).
  No dialog.
- Automation: the dialog named `tcc-launcher-notes-mcp`. After Allow, the
  Apple Event ran with no dialog (699 notes).
- The owner keeps the service running through the hand-installed launcher
  until the real implementation lands. The grant is on the cdhash, so do
  not rebuild or replace that binary without re-granting.
- Still unproven: an actual `brew upgrade` of python@3.12, a reboot, and a
  rebuild of the launcher.

## Unverified

- TCC attribution across a real `brew upgrade` of python@3.12, a reboot, and
  a launcher rebuild. Full Disk Access and Automation attribution to the
  parent launcher is proven (above).
- That a self-signed requirement satisfies these two services.
- The python@3.12 layout on MIMOLETTE (python@3.14 on ASIAGO was measured).
- Which brew upgrade job runs on MIMOLETTE.
- The notes-mcp source: whether it uses Apple Events, and what the
  `/health` 503 check compares. Both come from the brief; the source was
  not found locally.
