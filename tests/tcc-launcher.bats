#!/usr/bin/env bats
#
# Tests for app-setup/templates/tcc-launcher.c.
#
# The launcher spawns its one compiled-in program and waits (no exec), so
# TCC credits the launcher. Builds the real source with cc into a temp dir.
#
# Run with: bats tests/tcc-launcher.bats

bats_require_minimum_version 1.5.0

REPO_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
SRC="${REPO_DIR}/app-setup/templates/tcc-launcher.c"

setup() {
  # Cleared first: a skip must not leave an inherited value for teardown.
  TEST_TMPDIR=""
  command -v cc >/dev/null || skip "no C compiler"
  LAUNCHER_PID=""
  TEST_TMPDIR=$(mktemp -d)
  export TEST_TMPDIR
  LAUNCHER="${TEST_TMPDIR}/tcc-launcher"
}

teardown() {
  if [[ -n "${LAUNCHER_PID:-}" ]]; then
    kill -KILL "${LAUNCHER_PID}" 2>/dev/null || true
  fi
  [[ -n "${TEST_TMPDIR:-}" ]] && rm -rf "${TEST_TMPDIR}"
  return 0
}

# build PROGRAM: compile the launcher with PROGRAM as its one allowed path.
build() {
  cc -Wall -Wextra -Werror -O2 "-DTCC_LAUNCHER_PROGRAM=\"$1\"" -o "${LAUNCHER}" "${SRC}"
}

@test "passes the child's stdout and a zero exit through" {
  build /bin/echo
  run "${LAUNCHER}" /bin/echo hello world
  [ "${status}" -eq 0 ]
  [ "${output}" = "hello world" ]
}

@test "passes a non-zero exit status through" {
  build /bin/sh
  run "${LAUNCHER}" /bin/sh -c 'exit 3'
  [ "${status}" -eq 3 ]
}

@test "refuses a program other than the compiled-in one, and runs nothing" {
  build /bin/echo
  local marker="${TEST_TMPDIR}/ran"
  run "${LAUNCHER}" /usr/bin/touch "${marker}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"refusing /usr/bin/touch"*"runs only /bin/echo"* ]]
  [ ! -e "${marker}" ]
}

@test "refuses a path that only resolves to the compiled-in program" {
  # Exact string match: a symlink or a ./ spelling is not the same path.
  build /bin/echo
  ln -s /bin/echo "${TEST_TMPDIR}/echo-link"
  run "${LAUNCHER}" "${TEST_TMPDIR}/echo-link" hi
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"refusing"* ]]
  run "${LAUNCHER}" /bin/./echo hi
  [ "${status}" -eq 2 ]
}

@test "refuses a relative program name" {
  build /bin/echo
  run "${LAUNCHER}" echo hi
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"refusing echo"* ]]
}

@test "rejects a missing program argument" {
  build /bin/echo
  run "${LAUNCHER}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"usage: tcc-launcher /bin/echo"* ]]
}

@test "refuses everything when the compiled-in path is not absolute" {
  build echo
  run "${LAUNCHER}" echo hi
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"refusing"* ]]
}

@test "does not build without a compiled-in program" {
  run cc -Wall -Wextra -Werror -O2 -o "${LAUNCHER}" "${SRC}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"TCC_LAUNCHER_PROGRAM"* ]]
  [ ! -e "${LAUNCHER}" ]
}

@test "exits 127 when the compiled-in program cannot be spawned" {
  build /nonexistent/program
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
  build "${TEST_TMPDIR}/child.sh"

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
