#!/usr/bin/env bash
#
# tcc-launcher-setup.sh: build, sign and install one TCC launcher.
# Design: docs/plans/2026-12-02-stable-sign-python.md

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: tcc-launcher-setup.sh [--force] NAME IDENTIFIER PROGRAM

Builds app-setup/templates/tcc-launcher.c with PROGRAM compiled in, signs
it with the pinned identity, and puts it at
/usr/local/libexec/tcc-launcher-NAME (root:wheel, 755). The launcher then
runs only PROGRAM, spelled exactly as given here.

  NAME        letters, digits, '.', '_' or '-' (example: notes-mcp)
  IDENTIFIER  code signing identifier (example: local.host.tcc-launcher.notes-mcp)
  PROGRAM     absolute path of the one program the launcher may run
  --force     rebuild even if the installed launcher is current

Environment:
  SIGNING_IDENTITY_SHA1  required: SHA-1 of the signing certificate (40 hex)
  KEYCHAIN               default /Library/Keychains/System.keychain

It does not change any plist and grants nothing. A rebuilt launcher has a
new cdhash; its privacy grants may need to be given again.
USAGE
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${TCC_LAUNCHER_SRC:-${SCRIPT_DIR}/templates/tcc-launcher.c}"
INSTALL_DIR="${TCC_LAUNCHER_INSTALL_DIR:-/usr/local/libexec}"
KEYCHAIN="${KEYCHAIN:-/Library/Keychains/System.keychain}"
EXPIRY_WARN_DAYS=365

# Every command that signs, installs or deletes is injected, so tests stub it.
CC_BIN="${CC_BIN:-/usr/bin/cc}"
CODESIGN_BIN="${CODESIGN_BIN:-/usr/bin/codesign}"
SECURITY_BIN="${SECURITY_BIN:-/usr/bin/security}"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"
SUDO_BIN="${SUDO_BIN:-/usr/bin/sudo}"
INSTALL_BIN="${INSTALL_BIN:-/usr/bin/install}"
RM_BIN="${RM_BIN:-/bin/rm}"

WORK_PARENT="${TMPDIR:-/tmp}"
WORK_PARENT="${WORK_PARENT%/}"
WORK_DIR=""

log() {
  printf '[tcc-launcher-setup] %s\n' "$*"
}

warn() {
  printf '[tcc-launcher-setup] WARNING: %s\n' "$*" >&2
}

die() {
  printf '[tcc-launcher-setup] ERROR: %s\n' "$*" >&2
  exit 1
}

bad_usage() {
  printf '[tcc-launcher-setup] ERROR: %s\n' "$*" >&2
  usage >&2
  exit 2
}

# Delete only the directory this run made with mktemp.
cleanup() {
  if [[ -n "${WORK_DIR}" && "${WORK_DIR}" == "${WORK_PARENT}/tcc-launcher."* && -d "${WORK_DIR}" ]]; then
    "${RM_BIN}" -rf -- "${WORK_DIR}"
  fi
  WORK_DIR=""
}
trap cleanup EXIT

FORCE=false
ARGS=()
for arg in "$@"; do
  case "${arg}" in
    --force) FORCE=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*) bad_usage "unknown option: ${arg}" ;;
    *) ARGS+=("${arg}") ;;
  esac
done

[[ "${#ARGS[@]}" -eq 3 ]] || bad_usage "expected NAME IDENTIFIER PROGRAM"
NAME="${ARGS[0]}"
IDENTIFIER="${ARGS[1]}"
PROGRAM="${ARGS[2]}"

# NAME is a path component, IDENTIFIER goes in a quoted requirement and
# PROGRAM in a C string literal, so each gets a strict allowlist.
[[ "${NAME}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || bad_usage "bad NAME: '${NAME}'"
[[ "${IDENTIFIER}" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || bad_usage "bad IDENTIFIER: '${IDENTIFIER}'"
program_re='^/[A-Za-z0-9 ._+@/-]+$'
[[ "${PROGRAM}" =~ ${program_re} ]] \
  || bad_usage "bad PROGRAM: '${PROGRAM}' (absolute; letters, digits, space, . _ + @ / -)"
[[ -f "${PROGRAM}" && -x "${PROGRAM}" ]] || die "PROGRAM is not an executable file: ${PROGRAM}"

SHA1="$(printf '%s' "${SIGNING_IDENTITY_SHA1:-}" | tr '[:upper:]' '[:lower:]')"
[[ "${SHA1}" =~ ^[0-9a-f]{40}$ ]] \
  || die "SIGNING_IDENTITY_SHA1 must be the certificate's SHA-1 (40 hex characters)"
[[ -f "${SRC}" ]] || die "launcher source not found: ${SRC}"

DEST="${INSTALL_DIR}/tcc-launcher-${NAME}"
STAMP="${DEST}.stamp"
REQUIREMENT="identifier \"${IDENTIFIER}\" and certificate root = H\"${SHA1}\""

# Step 1. The list is captured first; see stable-sign.sh identity_list().
identity_present() {
  local list
  list="$("${SECURITY_BIN}" find-identity -p codesigning "${KEYCHAIN}" 2>/dev/null || true)"
  awk -v h="${SHA1}" 'tolower($2) == h {f = 1} END {exit !f}' <<<"${list}"
}

stamp_text() {
  local src_sha
  src_sha="$(shasum -a 256 "${SRC}" | awk '{print $1}')"
  [[ -n "${src_sha}" ]] || die "could not hash ${SRC}"
  printf 'source_sha256=%s\nprogram=%s\n' "${src_sha}" "${PROGRAM}"
}

# Step 6. Current means the same source and program, and a binary that
# still meets the requirement (so a new identifier or identity rebuilds).
installed_current() {
  local want="$1" have
  [[ -f "${STAMP}" && -f "${DEST}" ]] || return 1
  have="$(cat "${STAMP}")" || return 1
  [[ "${have}" == "${want}" ]] || return 1
  "${CODESIGN_BIN}" -v -R="${REQUIREMENT}" "${DEST}" >/dev/null 2>&1
}

# Steps 2 to 6.
build_sign_install() {
  local want="$1" bin
  WORK_DIR="$(mktemp -d "${WORK_PARENT}/tcc-launcher.XXXXXX")"
  bin="${WORK_DIR}/tcc-launcher-${NAME}"

  "${CC_BIN}" -Wall -Wextra -Werror -O2 "-DTCC_LAUNCHER_PROGRAM=\"${PROGRAM}\"" \
    -o "${bin}" "${SRC}" || die "compile failed"
  "${CODESIGN_BIN}" -f -s "${SHA1}" --identifier "${IDENTIFIER}" \
    --keychain "${KEYCHAIN}" "${bin}" || die "codesign failed"
  "${CODESIGN_BIN}" -v -R="${REQUIREMENT}" "${bin}" \
    || die "the signed build does not meet: ${REQUIREMENT}"
  printf '%s\n' "${want}" >"${WORK_DIR}/stamp"

  if [[ ! -d "${INSTALL_DIR}" ]]; then
    "${SUDO_BIN}" "${INSTALL_BIN}" -d -o root -g wheel -m 755 "${INSTALL_DIR}" \
      || die "could not create ${INSTALL_DIR}"
  fi
  # Spoil the old stamp first: if a later step fails, the next run rebuilds.
  if [[ -e "${STAMP}" ]]; then
    printf 'incomplete\n' >"${WORK_DIR}/stamp.incomplete"
    "${SUDO_BIN}" "${INSTALL_BIN}" -o root -g wheel -m 644 "${WORK_DIR}/stamp.incomplete" "${STAMP}" \
      || die "could not reset ${STAMP}"
  fi
  "${SUDO_BIN}" "${INSTALL_BIN}" -o root -g wheel -m 755 "${bin}" "${DEST}" \
    || die "could not install ${DEST}"
  "${SUDO_BIN}" "${INSTALL_BIN}" -o root -g wheel -m 644 "${WORK_DIR}/stamp" "${STAMP}" \
    || die "could not install ${STAMP}"
  "${CODESIGN_BIN}" -v -R="${REQUIREMENT}" "${DEST}" \
    || die "${DEST} does not meet: ${REQUIREMENT}"
  cleanup
  log "installed ${DEST} (runs only ${PROGRAM})"
}

# Step 8. Pick our certificate out of find-certificate -a -Z -p by SHA-1.
certificate_pem() {
  local list
  list="$("${SECURITY_BIN}" find-certificate -a -Z -p "${KEYCHAIN}" 2>/dev/null || true)"
  awk -v h="${SHA1}" '
    /^SHA-1 hash:/ { cur = tolower($3); next }
    /-----BEGIN CERTIFICATE-----/ { inblk = (cur == h) }
    inblk { print }
    /-----END CERTIFICATE-----/ { if (inblk) exit; inblk = 0 }
  ' <<<"${list}"
}

check_expiry() {
  local pem end seconds
  pem="$(certificate_pem || true)"
  if [[ -z "${pem}" ]]; then
    warn "could not read certificate ${SHA1} from ${KEYCHAIN}; its expiry is not checked"
    return 0
  fi
  if ! end="$("${OPENSSL_BIN}" x509 -noout -enddate <<<"${pem}" 2>/dev/null)"; then
    warn "could not parse certificate ${SHA1}; its expiry is not checked"
    return 0
  fi
  end="${end#notAfter=}"
  seconds=$((EXPIRY_WARN_DAYS * 86400))
  if "${OPENSSL_BIN}" x509 -noout -checkend "${seconds}" <<<"${pem}" >/dev/null 2>&1; then
    log "certificate ${SHA1} expires ${end}"
  else
    warn "certificate ${SHA1} expires ${end}: fewer than ${EXPIRY_WARN_DAYS} days left"
  fi
}

main() {
  identity_present || die "signing identity ${SHA1} not found in ${KEYCHAIN}"
  log "signing identity ${SHA1} present"

  local want
  want="$(stamp_text)"
  if [[ "${FORCE}" != "true" ]] && installed_current "${want}"; then
    log "${DEST} is current; nothing to build (use --force to rebuild)"
  else
    build_sign_install "${want}"
  fi

  # Step 7. codesign -d writes to stderr.
  log "designated requirement of ${DEST}:"
  "${CODESIGN_BIN}" -d -r- "${DEST}" 2>&1 || die "codesign -d failed for ${DEST}"

  check_expiry
}

main
