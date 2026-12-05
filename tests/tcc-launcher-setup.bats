#!/usr/bin/env bats
#
# Tests for app-setup/tcc-launcher-setup.sh. Every *_BIN is a stub; cc
# compiles for real into a temp dir. Run with: bats tests/tcc-launcher-setup.bats

bats_require_minimum_version 1.5.0

REPO_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
SCRIPT="${REPO_DIR}/app-setup/tcc-launcher-setup.sh"

SHA1="c04dd12c1a8c4c99a0eab5618f56d7ea4c0d821b"
OTHER_SHA1="0123456789abcdef0123456789abcdef01234567"
IDENT="local.testhost.tcc-launcher.demo"

# Throwaway self-signed certificates for the expiry check. The keys stay
# in the file temp dir and are never printed.
setup_file() {
  local d="${BATS_FILE_TMPDIR}" days
  for days in 30 3650; do
    openssl req -x509 -newkey rsa:2048 -nodes -days "${days}" -subj "/CN=test ${days}" \
      -keyout "${d}/key-${days}.pem" -out "${d}/cert-${days}.pem" >/dev/null 2>&1
  done
}

setup() {
  [[ -x /usr/bin/cc ]] || skip "no /usr/bin/cc"
  TEST_TMPDIR="$(mktemp -d)"
  export TEST_TMPDIR
  export TMPDIR="${TEST_TMPDIR}/tmp"
  mkdir -p "${TMPDIR}"
  MOCK_BIN="${TEST_TMPDIR}/mock"
  TRIPWIRE="${TEST_TMPDIR}/tripwire"
  mkdir -p "${MOCK_BIN}" "${TRIPWIRE}"
  export CALLS="${TEST_TMPDIR}/calls.log" TRIP_LOG="${TEST_TMPDIR}/tripwire.log"
  : >"${CALLS}"
  : >"${TRIP_LOG}"

  export SIGNING_IDENTITY_SHA1="${SHA1}"
  export KEYCHAIN="${TEST_TMPDIR}/System.keychain"
  export TCC_LAUNCHER_INSTALL_DIR="${TEST_TMPDIR}/libexec"
  export IDENTITY_FILE="${TEST_TMPDIR}/identity.present"
  export CERT_PEM="${BATS_FILE_TMPDIR}/cert-3650.pem"
  export OTHER_PEM="${BATS_FILE_TMPDIR}/cert-30.pem"
  export MOCK_SHA1="${SHA1}"
  touch "${IDENTITY_FILE}"
  DEST="${TCC_LAUNCHER_INSTALL_DIR}/tcc-launcher-demo"

  write_mocks
  # A bare (not injected) call to any of these hits a tripwire first.
  local verb
  for verb in sudo install rm mv security codesign launchctl cc; do
    {
      echo '#!/bin/sh'
      echo "echo \"${verb} \$*\" >>\"\${TRIP_LOG}\""
      echo 'exit 99'
    } >"${TRIPWIRE}/${verb}"
  done
  chmod +x "${MOCK_BIN}/"* "${TRIPWIRE}/"*
  export PATH="${TRIPWIRE}:${PATH}"
  export CC_BIN="${MOCK_BIN}/cc" CODESIGN_BIN="${MOCK_BIN}/codesign"
  export SECURITY_BIN="${MOCK_BIN}/security" SUDO_BIN="${MOCK_BIN}/sudo"
  export INSTALL_BIN="${MOCK_BIN}/install" RM_BIN="${MOCK_BIN}/rm"
}

teardown() {
  local trips=""
  [[ -n "${TRIP_LOG:-}" && -f "${TRIP_LOG}" ]] && trips="$(cat "${TRIP_LOG}")"
  [[ -n "${TEST_TMPDIR:-}" ]] && /bin/rm -rf "${TEST_TMPDIR}"
  # A command that bypassed its *_BIN reached a tripwire: fail the test.
  [[ -z "${trips}" ]] || {
    echo "tripwire hit: ${trips}" >&2
    return 1
  }
}

write_mocks() {
  # sudo: runs only a stub from MOCK_BIN, never anything else.
  cat >"${MOCK_BIN}/sudo" <<'EOF'
#!/bin/sh
echo "sudo $*" >>"${CALLS}"
[ -n "${SUDO_FAIL:-}" ] && exit 1
case "$1" in "$(dirname "$0")"/*) exec "$@" ;; esac
echo "sudo stub: refusing $1" >&2
exit 98
EOF
  # install: copies like install(1), without -o/-g (no root needed).
  cat >"${MOCK_BIN}/install" <<'EOF'
#!/bin/bash
echo "install $*" >>"${CALLS}"
dir=false; mode=""; args=()
while [ $# -gt 0 ]; do
  case "$1" in
    -d) dir=true; shift ;;
    -o|-g) shift 2 ;;
    -m) mode="$2"; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
case "${args[${#args[@]}-1]}" in "${TEST_TMPDIR}"/*) ;; *) echo "install stub: outside test dir" >&2; exit 97 ;; esac
if ${dir}; then mkdir -p "${args[0]}"; else cp "${args[0]}" "${args[1]}"; fi
[ -z "${mode}" ] || chmod "${mode}" "${args[${#args[@]}-1]}"
EOF
  cat >"${MOCK_BIN}/rm" <<'EOF'
#!/bin/sh
echo "rm $*" >>"${CALLS}"
EOF
  cat >"${MOCK_BIN}/cc" <<'EOF'
#!/bin/sh
echo "cc $*" >>"${CALLS}"
exec /usr/bin/cc "$@"
EOF
  cat >"${MOCK_BIN}/security" <<'EOF'
#!/bin/sh
echo "security $*" >>"${CALLS}"
case "$1" in
  find-identity)
    [ -f "${IDENTITY_FILE}" ] && echo "  1) $(echo "${MOCK_SHA1}" | tr a-f A-F) \"TESTHOST Local Code Signing\""
    echo "     1 identities found" ;;
  find-certificate)
    [ -n "${NO_CERT:-}" ] && exit 44
    echo "SHA-256 hash: AAAA"; echo "SHA-1 hash: 0123456789ABCDEF0123456789ABCDEF01234567"
    echo "keychain: \"${KEYCHAIN}\""; cat "${OTHER_PEM}"
    echo "SHA-256 hash: BBBB"; echo "SHA-1 hash: $(echo "${MOCK_SHA1}" | tr a-f A-F)"
    echo "keychain: \"${KEYCHAIN}\""; cat "${CERT_PEM}" ;;
  *) exit 1 ;;
esac
EOF
  # codesign: the signature is a trailing "#SIG:<id>|<sha1>" line in the file.
  cat >"${MOCK_BIN}/codesign" <<'EOF'
#!/bin/bash
echo "codesign $*" >>"${CALLS}"
case "$1" in
  -f)
    [ -n "${SIGN_FAIL:-}" ] && exit 1
    [ -f "${IDENTITY_FILE}" ] || exit 1
    printf "\n#SIG:%s|%s\n" "$5" "${MOCK_SIG_SHA1:-$3}" >>"$8" ;;
  -v)
    req="${2#-R=}"; have=$(grep -a '^#SIG:' "$3" 2>/dev/null | tail -1)
    id=$(sed -n 's/^identifier "\([^"]*\)".*/\1/p' <<<"${req}")
    cert=$(sed -n 's/.*certificate root = H"\([0-9a-f]*\)".*/\1/p' <<<"${req}")
    [ -n "${have}" ] && [ "${have}" = "#SIG:${id}|${cert}" ] ;;
  -d)
    have=$(grep -a '^#SIG:' "$3" | tail -1); have=${have#\#SIG:}
    echo "designated => identifier \"${have%|*}\" and certificate root = H\"${have#*|}\"" >&2 ;;
  *) exit 1 ;;
esac
EOF
}

calls() { grep -E "$1" "${CALLS}" || true; }

# ---------------------------------------------------------------------------
# Input checks: each runs before any stub is called.
# ---------------------------------------------------------------------------

@test "no arguments: usage, exit 2, nothing called" {
  run "${SCRIPT}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Usage: tcc-launcher-setup.sh"* ]]
  [ ! -s "${CALLS}" ]
}

@test "--force alone (as run-app-setup would pass it) is a usage error" {
  run "${SCRIPT}" --force
  [ "${status}" -eq 2 ]
  [ ! -s "${CALLS}" ]
}

@test "a NAME that could leave the install directory is refused" {
  local n
  for n in ../evil a/b .hidden "a b"; do
    run "${SCRIPT}" "${n}" "${IDENT}" /bin/echo
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"bad NAME"* ]]
  done
  [ ! -s "${CALLS}" ]
}

@test "an IDENTIFIER that could break the requirement string is refused" {
  run "${SCRIPT}" demo 'a" or anchor apple "' /bin/echo
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"bad IDENTIFIER"* ]]
  [ ! -s "${CALLS}" ]
}

@test "a relative or unsafe PROGRAM is refused" {
  local p
  for p in echo 'bin/echo' '/tmp/a"b' '/tmp/a\b' $'/tmp/a\nb'; do
    run "${SCRIPT}" demo "${IDENT}" "${p}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"bad PROGRAM"* ]]
  done
  [ ! -s "${CALLS}" ]
}

@test "a PROGRAM that is not an executable file is refused" {
  run "${SCRIPT}" demo "${IDENT}" /nonexistent/python
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"not an executable file"* ]]
  [ ! -s "${CALLS}" ]
}

@test "a missing or malformed SIGNING_IDENTITY_SHA1 is refused" {
  local v
  for v in "" "not-a-hash" "${SHA1}0"; do
    SIGNING_IDENTITY_SHA1="${v}" run "${SCRIPT}" demo "${IDENT}" /bin/echo
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"SIGNING_IDENTITY_SHA1 must be"* ]]
  done
  [ ! -s "${CALLS}" ]
}

@test "step 1: a missing identity is a hard error; nothing is built or installed" {
  /bin/rm -f "${IDENTITY_FILE}"
  run "${SCRIPT}" demo "${IDENT}" /bin/echo
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"signing identity ${SHA1} not found"* ]]
  [ -z "$(calls '^(cc|codesign|sudo|install) ')" ]
  [ ! -e "${DEST}" ]
}

@test "step 1: an identity with another hash does not count" {
  MOCK_SHA1="${OTHER_SHA1}" run "${SCRIPT}" demo "${IDENT}" /bin/echo
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"not found"* ]]
  [ -z "$(calls '^(cc|codesign|sudo) ')" ]
}
