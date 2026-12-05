# Stable privacy grants for a Python LaunchAgent (MIMOLETTE)

Date: 2026-12-02. Status: plan, decisions made 2026-12-02 and
2026-12-04. Option B is
proven for Full Disk Access and Automation on MIMOLETTE (see "Proof
result"). The launcher is hand installed there, ad hoc signed. The real
implementation is not built.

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

### How the identity is made and used (read from the source)

- `stable-sign.sh:199-201`: `openssl req -x509 -newkey rsa:2048 -sha256
  -days 3650 -nodes`. The certificate is self-signed, with EKU codeSigning,
  `CA:false`, CN `<HOSTNAME> Local Code Signing`, O `mac-server-setup`
  (`:184-197`).
- `:205-210`: the key and certificate become a PKCS#12 file with a random
  one-time password and legacy PBE algorithms. `security import` cannot
  read OpenSSL 3's default encryption (`stable-signing.md:151-152`).
- `:216-217`: `sudo -n security import ... -k System.keychain -T
  /usr/bin/codesign -T /usr/bin/security`. There is no `-x` flag. The
  component doc shows only `-T /usr/bin/codesign` (`stable-signing.md:145-146`).
  The script and the doc disagree.
- `:221`: the temp directory with the clear key is deleted. So the only copy
  of TILSIT's private key is in TILSIT's System keychain.
- `:150-169`: the identity is found by its label, and `cert_sha1` reads its
  SHA-1 from `security find-identity`. `:171-179`: if no identity has that
  label, the script creates a new one without asking.
- `:302`: `codesign -f -s <sha1> --identifier <prefix>.<bin> --keychain
  System.keychain`. Signing is by hash, not by label.
- No trust setting is added. `find-identity -v` hides the identity as
  untrusted, and codesign still signs with it (`:151-152`,
  `stable-signing.md:153-157`).
- Expiry: 3650 days. TILSIT's identity was made about 2026-09, so it expires
  about 2036-09 (inferred from the doc's "until 2036", `stable-signing.md:158`).

## Findings

### 1. Does it work for Full Disk Access and Automation?

**Proven for option B with an ad hoc launcher on MIMOLETTE, 2026-12-02**
(see "Proof result"). The text below is the state before that run.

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
(`config/config.conf:4` `SERVER_NAME=MIMOLETTE`). Option B needs no hook
after a brew upgrade, so which upgrade job runs there no longer matters.

## Options

| | Grant survives upgrade | Python security updates | Complexity | Silent breakage |
| --- | --- | --- | --- | --- |
| **A** Mirror and re-sign the whole framework under `/usr/local/stable/python@3.12/` | Yes, if re-signed after each upgrade | Yes, after each re-sync | High: rewrite install names, re-sign every Mach-O, re-point `pyvenv.cfg` and the venv symlinks, add a hook on MIMOLETTE | A missed re-sync runs a stale or broken interpreter; extension modules that `brew cleanup` deletes |
| **B** Signed spawn-and-wait launcher at a fixed path, as the LaunchAgent program | Yes (proven with a new interpreter, see below) | Yes, Homebrew as now | Low: about 100 lines of C and an install step | A rebuild of an ad hoc launcher needs a re-grant |
| **C** Minimal `.app` wrapper that spawns Python | Same as B | Yes | Medium: B plus a bundle, Info.plist and bundle signing | Same as B; bundle-ID keying is not measured |
| **D** `brew pin python@3.12` | Yes | **No** | Trivial | No security fixes; the pin is easy to forget |
| **E** uv standalone Python at a fixed path, re-signed once | Yes, until updated | Only by hand; each update moves the path | Medium | Unpatched Python; a new uv path breaks the grant |

A plain `exec` launcher does not work: the exec replaces it with
`Python.app`. `/bin/bash` already has Full Disk Access on MIMOLETTE.
Starting the job with it also does not work: by the TILSIT rule, Python
would become the responsible process.

## Recommendation

**B: a spawn-and-wait launcher.** It moves the grant off the interpreter,
so `python@3.12` upgrades change nothing that TCC keys on, and Python
still gets Homebrew updates. MIMOLETTE needs no post-upgrade hook, and
TILSIT's `STABLE_TARGETS` stays as it is.

## Decisions (owner, 2026-12-02)

1. **Signing: a real identity, shared by all Macs.** The launcher is signed
   with an identity in the System keychain, as stable-sign does on TILSIT.
   It is not ad hoc. One identity serves TILSIT, MIMOLETTE and ASIAGO. The
   master copy is in 1Password. No per-machine identities.
2. **Home: this repo.** The launcher and its installer live in
   `mac-server-setup`. `mac-dev-server-setup` takes them from here.
3. **No pin of `python@3.12`.** Dropped: the launcher is already live by
   hand on MIMOLETTE.
4. **Alert by email, not ntfy.** The owner: "this isn't a critical service."
   A lost grant must still be loud and obvious, never only a log line or a
   dialog. One email per failure, not repeated.

### Owner decisions, 2026-12-04

These answer the eight open questions of 2026-12-02. They record the
owner's choices. Where one forces a further choice, it is under
"Still open" below.

1. **Master identity: keep TILSIT's existing one.** The owner: "keep the
   same signing if there's no reason to switch." The plan's condition
   stands: task 3 must show that the key exports from TILSIT without
   trouble. If it does not, the question comes back to the owner.
2. **Key reach: non-extractable on every Mac.** Import with `-x` and only
   `-T /usr/bin/codesign` on every Mac. Only 1Password holds an exportable
   copy. Consequence for TILSIT (a task, not a new decision): its current
   copy is extractable and has a wide ACL. After the export to 1Password,
   TILSIT needs a re-import in the new form (task 4), after the keychain
   backup and verify. The re-import should not change the certificate
   hash, because it is the same certificate. This is inferred; the plan
   has not verified it. Task 4 checks the hash before and after.
3. **Launcher target: compiled in.** The one allowed program path is
   compiled into each launcher.
4. **mac-dev-server-setup takes the code by a pinned-commit download**
   with a SHA-256 check.
5. **Email from MIMOLETTE: this repo's `msmtp-setup.sh` and
   `alert-lib.sh`.** ralph-burndown is retired. The owner: "ralph has been
   gone for months. if there's any remaining config, there shouldn't be."
   The "reuse ralph-burndown" option is dropped. See "Follow-up" below.
6. **Broken mail path: send an ntfy push.** When the alert email cannot
   be sent, send an ntfy push. The owner: "can we send an ntfy? those have
   been very reliable." This replaces the weekly "still alive" email. It
   does not reverse decision 4 of 2026-12-02: email stays the normal
   channel, and ntfy is only the fallback when the email send fails.
7. **Keep the "RESOLVED" email.**
8. **The installer warns** when the certificate has fewer than 365 days
   left.

Out of scope here: "fewer keychains per machine" is a separate long-term
goal. "Move secrets out of keychains" was rejected.

## Design: one shared signing identity

### What the requirement depends on

- Verified (TILSIT, network volumes, `stable-signing.md:92-96`): a binary
  signed with the self-signed identity gets the requirement
  `identifier "<id>" and certificate root = H"<sha1>"`.
- Inferred from that text: the requirement names only the identifier and
  the certificate hash. It names nothing about the Mac. So the same
  certificate and identifier should give the same requirement on any Mac.
  Not measured.
- Assumed: a self-signed requirement satisfies Full Disk Access and
  Automation. The proof used an ad hoc launcher only. Task 7 tests this.
- Verified for network volumes only (`stable-signing.md:88`): TCC also
  keys on the path. A copy at a new path prompted again. Assumed for Full
  Disk Access and Automation.

### Master copy and distribution

- The master is one PKCS#12 file (certificate plus private key) with a
  strong password. It is stored in 1Password as a file attachment. The
  password is a separate field of the same item.
- Do not store it as PEM text in a 1Password text field. A known issue:
  1Password flattens PEM line breaks.
- Each Mac imports the file into `/Library/Keychains/System.keychain` with
  `-T /usr/bin/codesign`. The same legacy PBE algorithms apply, as in
  `stable-sign.sh:207-209`.
- Back up and verify the System keychain on that Mac before every import.
  This is a standing rule for every keychain change.
- No trust setting is needed. Verified for codesign on TILSIT
  (`stable-signing.md:153-157`). Not checked on MIMOLETTE or ASIAGO.
- Every consumer pins the identity by SHA-1 from config, for example
  `CODESIGN_IDENTITY_SHA1`. It never finds it by label, and it never
  creates one. A missing or different identity is a hard error.

### If TILSIT's identity becomes the master

- TILSIT's stable binaries keep their requirement, so no re-grant there.
  This is inferred: the certificate hash does not change.
- Its private key must be exported from TILSIT's System keychain. `man
  security` says `-x` makes a key non-extractable, and `:216-217` did not
  pass `-x`. So the key is probably exportable. Not tested.
- The export may need an admin password or a GUI approval. Not tested.
- The label stays `TILSIT Local Code Signing` on every Mac. That is only a
  name, but it may confuse. Pinning by SHA-1 makes the label irrelevant.

### If a new identity becomes the master

- It can be made on one Mac in a temp directory, straight into 1Password,
  and never written to a keychain with an extractable key.
- TILSIT's stable binaries (`podman-remote`, `gtimeout`, `bash`) change
  requirement. `stable-signing.md:158-160` says this costs one prompt per
  binary.
- On TILSIT an unanswered prompt blocks services. Measured stalls: 35
  minutes on 2026-09-03 and 19 hours on 2026-09-17
  (`stable-signing.md:16-20`, `:42-50`). So the switch needs someone at the
  screen.

### MIMOLETTE's switch from ad hoc to the shared identity

- The installed launcher's grant is on its cdhash (`experiments/tcc-launcher/README.md`,
  Result). A signed binary has a new requirement. Assumed: TCC treats it as
  a new client.
- So the switch needs one attended Full Disk Access grant and one attended
  Automation click. It is done once.

## Design: the launcher's home and install flow

### In this repo

- `app-setup/templates/tcc-launcher.c`: promoted from
  `experiments/tcc-launcher/tcc-launcher.c`, with one change for decision
  3: it runs only the one program path compiled into it. Its tests move
  with it from `tests/tcc-launcher.bats`, and gain a case that a different
  program is refused.
- `app-setup/tcc-launcher-setup.sh <name> <identifier>`: one installer for
  any Mac. How it receives the program path is under "Still open". It does
  these steps:
  1. Check that the identity with the configured SHA-1 is present. Fail
     loudly if not.
  2. Build with `/usr/bin/cc` in a temp directory. The proof built on
     MIMOLETTE, so a compiler is there.
  3. Sign with `codesign -f -s <sha1> --identifier <identifier>`.
  4. Verify with `codesign -v -R='identifier "<id>" and certificate root =
     H"<sha1>"'`.
  5. Install with `sudo install -o root -g wheel -m 755` into
     `/usr/local/libexec/tcc-launcher-<name>`. That is the proven path. A
     root-owned file is a stronger boundary than stable-sign's admin-owned
     mirror.
  6. Store the source SHA-256 next to it. Rebuild only when the source or
     the compiled-in path changes, or with `--force`.
  7. Print `codesign -d -r-` so the owner can compare it with the last run.
  8. Read the certificate's expiry. Warn when fewer than 365 days remain
     (decision 8).
- The installer does not change any plist and does not grant anything.

### Identifier

The proof used `local.tcc-launcher.notes-mcp`, with no host. Stable-sign
uses `local.<host>.stable.<bin>`. A per-host identifier keeps a binary from
one Mac from matching a grant on another, unless someone re-signs it. It
gives no protection against a leaked key. Recommendation:
`local.<host>.tcc-launcher.<name>`, to match stable-sign. Either choice is
cheap to change before the first signed grant.

### How mac-dev-server-setup takes it

- Verified: its local clone is `~/Developer/mac-dev-server-setup` (by
  origin URL). It has no `.gitmodules` and no code that fetches from this
  repo.
- Verified: its setup package comes from `prep-airdrop.sh`, which copies
  only its own `app-setup/*.sh` (`prep-airdrop.sh:703-709`).
- Decision 4 (2026-12-04): a pinned-commit download with a SHA-256
  check, as in its `prep-airdrop.sh`.

## Design: the grant-loss alert

### What exists

- This repo: `app-setup/templates/alert-lib.sh` sends email through msmtp
  and Gmail (`docs/components/msmtp-alert-email.md`). `msmtp-setup.sh`
  installs it. The account name is a variable (`OPERATOR_USERNAME`,
  `msmtp-setup.sh:45`).
- `alert_transition` sends once when a condition turns bad. With
  `ALERT_REMINDER_SECONDS` unset it does not repeat. It sends one
  "RESOLVED" email when the condition clears (`alert-lib.sh:162-176`).
- A failed send is retried on the next run. It is logged as `ERROR`
  (`alert-lib.sh:117-119`, `:169-170`). That log line is all that remains if
  mail is broken.
- mac-dev-server-setup: `msmtp` is in `config/formulae.txt:56-58`, for
  ralph-burndown's nightly failure emails. The comment names a script
  `bootstrap-msmtp-keychain.sh` in ralph-burndown. No local clone of
  ralph-burndown exists, so its config was not read.
- Its automount spec deferred email because no root-owned msmtp config
  exists (`docs/specs/2026-04-24-external-storage-automount-design.md:157-158`).
- No ntfy code exists in either repo.

### The check

- A LaunchAgent on MIMOLETTE runs every 15 minutes. It reads
  `curl -s localhost:18792/health` and parses `"database"`.
- Verified signal (Result, step 3): a lost grant gives
  `"database":"unreachable: OperationalError"`. A healthy service gives
  `"database":"ok"`. The HTTP status is not the signal: it is 503 whenever
  Notes.app is closed.
- Bad means `"database"` is not `ok`, or no answer at all, for 1 hour.
- It uses `alert_transition` with no reminder. Subject example: "Notes MCP on
  MIMOLETTE cannot read Notes; its privacy grant is probably lost". The
  body links the doc anchor from task 9.
- So `/health` already reports the grant. The old step that changed
  `/health` in notes-mcp is not needed for Full Disk Access.

## Implementation tasks (in order)

These replace the earlier "Implementation steps". The old path
`/usr/local/stable/launchers/` is dropped for the proven
`/usr/local/libexec/` path.

1. **stable-sign.sh: pin the identity by SHA-1.** Add a
   `SIGNING_IDENTITY_SHA1` setting. When set, find the identity by hash,
   and fail if it is missing. Never create one in that mode. Tests in
   `tests/stable-sign.bats`.
2. **Fix the ACL mismatch** between `stable-sign.sh:217` and
   `stable-signing.md:145-146`, per decision 2: `-x` and only `-T
   /usr/bin/codesign`. Check that stable-sign still signs with a key
   imported that way.
   Code part done (`-x`, only `-T /usr/bin/codesign`; tests assert it).
   NOT done: signing with a key imported that way; deferred to the attended
   session (tasks 3/4), because agents never change a keychain.
3. **Export the master identity from TILSIT** (decision 1). Show that the
   key exports without trouble; if it does not, stop and take it back to
   the owner. Store the `.p12` and its password in 1Password. Record its
   SHA-1 in each repo's config. Owner task, with a written runbook.
4. **Import procedure** in `docs/components/stable-signing.md`: back up the
   keychain, verify the backup, import with `-x` and `-T
   /usr/bin/codesign` (decision 2), then check with `security
   find-identity -p codesigning System.keychain`. This also covers
   TILSIT's re-import, after the export in task 3: record the
   certificate SHA-1 before and after, and confirm that the stable
   binaries still verify. The hash should not change (inferred, not yet
   verified).
5. **Promote the launcher**: move `tcc-launcher.c` and its tests into
   `app-setup/templates/` and `tests/`. Remove `experiments/tcc-launcher/`
   after task 8.
6. **Write `app-setup/tcc-launcher-setup.sh`** as designed above, with
   `tests/tcc-launcher-setup.bats`. Mock `codesign`, `security` and `sudo`.
   Stub every destructive command.
7. **MIMOLETTE switch (owner, attended).** Import the identity. Run the
   installer for `notes-mcp`. Grant Full Disk Access to the new binary.
   Answer the Automation prompt. Check `"database":"ok"`. Then run the
   installer with `--force` and restart the job. The requirement must not
   change, and no prompt may appear. This proves the self-signed
   requirement for both services.
8. **Wire mac-dev-server-setup** per decision 4, in that repo: a
   pinned-commit download of the files with a SHA-256 check.
9. **Docs**: a section "Interpreters (Python)" in
   `docs/components/stable-signing.md`, with an anchor for the alert link.
   Add the new files to the Stable Signing list in `CLAUDE.md`.
10. **Email on MIMOLETTE** with this repo's `msmtp-setup.sh` and
    `alert-lib.sh` (decision 5). Add the ntfy push for a failed email send
    (decision 6); settle where its topic and secret come from first (see
    "Still open"). Then the health-check LaunchAgent. Test with a forced
    bad state and confirm one email arrives. Test with a forced mail
    failure and confirm one ntfy push arrives.
11. **Later, owner, attended:** a real `brew upgrade` of python@3.12 and a
    reboot. Confirm `"database":"ok"` and no prompt each time.

## Open questions

All eight questions of 2026-12-02 are answered. See "Owner decisions,
2026-12-04" under "Decisions".

### Still open

These follow from the decisions. The owner has not made them.

- **How the installer gets the program path** (decision 3). It could be an
  argument, or a config value. The path is compiled into the launcher
  either way.
- **Where the ntfy topic and secret come from on MIMOLETTE** (decision 6).
  No ntfy code exists in this repo, and no documented ntfy pattern exists
  here. Task 10 settles it. Nothing is invented here.

### Follow-up (not part of these tasks)

- Find and list any leftover ralph-burndown config, for example the
  msmtp comment in mac-dev-server-setup `config/formulae.txt:56-58`. The
  owner approves the list before anything is removed. Nothing is removed
  by this plan.

## Verification procedure

Replaced. The proof below covers attribution. Task 7 covers the signed
binary. Task 11 covers a real upgrade and a reboot.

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

## Verified and assumed

Verified:

- Full Disk Access and Automation attribute to the ad hoc launcher (proof,
  above).
- How stable-sign makes, imports and finds its identity (source lines
  cited above).
- `/health` reports a lost grant in `"database"` (proof, step 3).
- `alert_transition` sends once and does not repeat by default
  (`alert-lib.sh:162-176`).
- No email or ntfy code exists in mac-dev-server-setup. It has the `msmtp`
  formula only.

Assumed, with the task that tests it:

- A self-signed requirement satisfies Full Disk Access and Automation
  (task 7).
- The same certificate gives the same requirement on another Mac (task 7).
- TILSIT's key can be exported (task 3).
- Full Disk Access and Automation also key on the path (not planned; only
  measured for network volumes).
- A signed launcher counts as a new client and needs a re-grant (task 7).
- The behaviour across a real `brew upgrade` and a reboot (task 11).
- The python@3.12 layout on MIMOLETTE (python@3.14 on ASIAGO was measured).
- Whether notes-mcp needs Apple Events. The proof tested osascript only.
