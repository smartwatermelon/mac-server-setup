#!/usr/bin/env bats
#
# Tests for experiments/tcc-launcher/tcc-launcher.c.
#
# The launcher spawns a child and waits (it never execs), so macOS TCC can
# attribute the child's file access to it. These tests compile the real
# source with the system compiler. No TCC, signing or sudo is involved.
#
# Run with: bats tests/tcc-launcher.bats

bats_require_minimum_version 1.5.0

REPO_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
SRC="${REPO_DIR}/experiments/tcc-launcher/tcc-launcher.c"

setup() {
  command -v cc >/dev/null || skip "no C compiler"
  LAUNCHER_PID=""
  TEST_TMPDIR=$(mktemp -d)
  export TEST_TMPDIR
  LAUNCHER="${TEST_TMPDIR}/tcc-launcher"
  cc -Wall -Wextra -Werror -O2 -o "${LAUNCHER}" "${SRC}"
}

teardown() {
  if [[ -n "${LAUNCHER_PID:-}" ]]; then
    kill -KILL "${LAUNCHER_PID}" 2>/dev/null || true
  fi
  [[ -n "${TEST_TMPDIR:-}" ]] && rm -rf "${TEST_TMPDIR}"
  return 0
}

@test "passes the child's stdout and a zero exit through" {
  run "${LAUNCHER}" /bin/echo hello world
  [ "${status}" -eq 0 ]
  [ "${output}" = "hello world" ]
}

@test "passes a non-zero exit status through" {
  run "${LAUNCHER}" /bin/sh -c 'exit 3'
  [ "${status}" -eq 3 ]
}

@test "rejects a relative child path" {
  run "${LAUNCHER}" echo hi
  [ "${status}" -eq 2 ]
}

@test "rejects a missing child path argument" {
  run "${LAUNCHER}"
  [ "${status}" -eq 2 ]
}

@test "exits 127 when the child cannot be spawned" {
  run -127 "${LAUNCHER}" /nonexistent/program
  [ "${status}" -eq 127 ]
}

@test "child is a separate process, launcher stays its parent, SIGTERM is forwarded" {
  cat >"${TEST_TMPDIR}/child.sh" <<'CHILD'
#!/bin/sh
echo "$$ $PPID" >"$1"
exec sleep 30
CHILD
  chmod +x "${TEST_TMPDIR}/child.sh"

  "${LAUNCHER}" "${TEST_TMPDIR}/child.sh" "${TEST_TMPDIR}/pids" \
    >/dev/null 2>&1 </dev/null &
  LAUNCHER_PID=$!
  local launcher_pid="${LAUNCHER_PID}"

  for _ in $(seq 1 50); do
    [[ -s "${TEST_TMPDIR}/pids" ]] && break
    sleep 0.1
  done
  [ -s "${TEST_TMPDIR}/pids" ]

  local child_pid child_ppid
  read -r child_pid child_ppid <"${TEST_TMPDIR}/pids"
  [ "${child_pid}" != "${launcher_pid}" ]
  [ "${child_ppid}" = "${launcher_pid}" ]
  kill -0 "${launcher_pid}"

  kill -TERM "${launcher_pid}"
  local rc=0
  wait "${launcher_pid}" || rc=$?
  [ "${rc}" -eq 143 ]
  run kill -0 "${child_pid}"
  [ "${status}" -ne 0 ]
}
