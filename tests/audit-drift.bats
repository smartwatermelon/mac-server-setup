#!/usr/bin/env bats
#
# Tests for the 2026-12-02 audit decisions:
#   - keys-only sshd drop-in and AcceptEnv drop-in (scripts/server/setup-ssh-access.sh)
#   - firewall stealth mode (scripts/server/setup-firewall.sh)
#   - automatic macOS update keys (scripts/server/setup-auto-updates.sh)
# Run with: bats tests/audit-drift.bats
#
# The functions are extracted from the scripts. sudo is a pass-through function,
# and every state-changing tool (socketfilterfw, defaults) is a stub that records
# its arguments, so no test changes the real system. sshd drop-ins are written
# under a temp directory (SSHD_CONFIG_DIR).

BATS_TEST_FILENAME="${BATS_TEST_FILENAME:-}"
REPO_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
SSH_SCRIPT="${REPO_DIR}/scripts/server/setup-ssh-access.sh"
FIREWALL_SCRIPT="${REPO_DIR}/scripts/server/setup-firewall.sh"
UPDATES_SCRIPT="${REPO_DIR}/scripts/server/setup-auto-updates.sh"

extract() { sed -n "/^$2() {/,/^}/p" "$1"; }

setup() {
  TEST_TMPDIR=$(mktemp -d)
  export CALLS="${TEST_TMPDIR}/calls"
  : >"${CALLS}"
  export SSHD_CONFIG_DIR="${TEST_TMPDIR}/sshd_config.d"
  mkdir -p "${SSHD_CONFIG_DIR}"

  export SOCKETFILTERFW_BIN="${TEST_TMPDIR}/socketfilterfw"
  export DEFAULTS_BIN="${TEST_TMPDIR}/defaults"
  for stub in "${SOCKETFILTERFW_BIN}" "${DEFAULTS_BIN}"; do
    cat >"${stub}" <<'STUB'
#!/usr/bin/env bash
echo "$(basename "$0") $*" >>"${CALLS}"
exit 0
STUB
    chmod +x "${stub}"
  done

  local fn="${TEST_TMPDIR}/fns.sh"
  cat >"${fn}" <<'STUBS'
sudo() {
  while [[ "$1" == "-p" ]]; do shift 2; done
  "$@"
}
log() { echo "log: $*"; }
show_log() { echo "show: $*"; }
log_error() { echo "log_error: $*"; }
collect_warning() { echo "collect_warning: $1"; }
CURRENT_SCRIPT_SECTION=test
set_section() { :; }
STUBS
  {
    sed -n "/^SSH_KEYGEN_BIN=/p" "${SSH_SCRIPT}"
    extract "${SSH_SCRIPT}" has_authorized_key
    extract "${SSH_SCRIPT}" write_sshd_dropin
    extract "${SSH_SCRIPT}" ensure_keys_only_ssh
    extract "${FIREWALL_SCRIPT}" enable_stealth_mode
    echo 'SOFTWAREUPDATE_PLIST="/test/com.apple.SoftwareUpdate"'
    sed -n '/^SOFTWAREUPDATE_KEYS=/p' "${UPDATES_SCRIPT}"
    extract "${UPDATES_SCRIPT}" setup_softwareupdate
  } >>"${fn}"
  for name in has_authorized_key write_sshd_dropin ensure_keys_only_ssh enable_stealth_mode setup_softwareupdate; do
    grep -q "^${name}() {" "${fn}"
  done
  # shellcheck source=/dev/null
  source "${fn}"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

@test "keys-only: no authorized_keys file skips with a loud warning and writes nothing" {
  run ensure_keys_only_ssh "${TEST_TMPDIR}/missing"
  [ "$status" -eq 0 ]
  [[ "${output}" == *"collect_warning: SKIPPED keys-only ssh"* ]]
  [ ! -e "${SSHD_CONFIG_DIR}/000-keys-only.conf" ]
}

@test "keys-only: a file with only comments counts as no key" {
  printf '# nothing here\n\n' >"${TEST_TMPDIR}/ak"
  run ensure_keys_only_ssh "${TEST_TMPDIR}/ak"
  [[ "${output}" == *"SKIPPED"* ]]
  [ ! -e "${SSHD_CONFIG_DIR}/000-keys-only.conf" ]
}

@test "keys-only: a fake ssh-ed25519 line with a bad body is not a key" {
  echo 'ssh-ed25519 AAAAC3Nza-garbage test@host' >"${TEST_TMPDIR}/ak"
  run ensure_keys_only_ssh "${TEST_TMPDIR}/ak"
  [[ "${output}" == *"SKIPPED"* ]]
  [ ! -e "${SSHD_CONFIG_DIR}/000-keys-only.conf" ]
}

@test "keys-only: a truncated real key is not a key" {
  ssh-keygen -q -t ed25519 -N '' -f "${TEST_TMPDIR}/k"
  cut -c1-40 "${TEST_TMPDIR}/k.pub" >"${TEST_TMPDIR}/ak"
  run ensure_keys_only_ssh "${TEST_TMPDIR}/ak"
  [[ "${output}" == *"SKIPPED"* ]]
  [ ! -e "${SSHD_CONFIG_DIR}/000-keys-only.conf" ]
}

@test "keys-only: with a key, writes exactly the two settings" {
  ssh-keygen -q -t ed25519 -N '' -f "${TEST_TMPDIR}/k"
  cp "${TEST_TMPDIR}/k.pub" "${TEST_TMPDIR}/ak"
  run ensure_keys_only_ssh "${TEST_TMPDIR}/ak"
  [ "$status" -eq 0 ]
  local content
  content="$(cat "${SSHD_CONFIG_DIR}/000-keys-only.conf")"
  [ "${content}" = "PasswordAuthentication no
KbdInteractiveAuthentication no" ]
}

@test "keys-only: second run is idempotent and does not rewrite" {
  ssh-keygen -q -t ed25519 -N '' -f "${TEST_TMPDIR}/k"
  cp "${TEST_TMPDIR}/k.pub" "${TEST_TMPDIR}/ak"
  ensure_keys_only_ssh "${TEST_TMPDIR}/ak" >/dev/null
  touch -t 200001010000 "${SSHD_CONFIG_DIR}/000-keys-only.conf"
  touch -t 200101010000 "${TEST_TMPDIR}/ref"
  run ensure_keys_only_ssh "${TEST_TMPDIR}/ak"
  [[ "${output}" == *"already present"* ]]
  [ "${SSHD_CONFIG_DIR}/000-keys-only.conf" -ot "${TEST_TMPDIR}/ref" ]
}

@test "AcceptEnv drop-in: written once with the setting on its own line" {
  write_sshd_dropin "200-claude-env.conf" "# comment
AcceptEnv OP_SERVICE_ACCOUNT_TOKEN" >/dev/null
  grep -Fxq "AcceptEnv OP_SERVICE_ACCOUNT_TOKEN" "${SSHD_CONFIG_DIR}/200-claude-env.conf"
}

@test "script wires both drop-ins and checks the admin key file" {
  grep -q 'write_sshd_dropin "200-claude-env.conf"' "${SSH_SCRIPT}"
  grep -Fq "ensure_keys_only_ssh \"/Users/\${ADMIN_USERNAME}/.ssh/authorized_keys\"" "${SSH_SCRIPT}"
}

@test "stealth mode: calls socketfilterfw --setstealthmode on" {
  run enable_stealth_mode
  [ "$status" -eq 0 ]
  grep -Fxq "socketfilterfw --setstealthmode on" "${CALLS}"
}

@test "firewall script still leaves signed-software setting alone" {
  run grep -q -- '--setallowsigned' "${FIREWALL_SCRIPT}"
  [ "$status" -ne 0 ]
  grep -q 'enable_stealth_mode$' "${FIREWALL_SCRIPT}"
}

@test "software update: writes the five automatic-install keys" {
  run setup_softwareupdate
  [ "$status" -eq 0 ]
  for key in AutomaticCheckEnabled AutomaticDownload AutomaticallyInstallMacOSUpdates ConfigDataInstall CriticalUpdateInstall; do
    grep -Fxq "defaults write /test/com.apple.SoftwareUpdate ${key} -bool true" "${CALLS}"
  done
}

@test "software update: no script text still says download-only" {
  ! grep -qi 'download-only\|download only' "${UPDATES_SCRIPT}"
}
