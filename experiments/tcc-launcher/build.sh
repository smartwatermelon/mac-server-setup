#!/usr/bin/env bash
#
# Usage: build.sh [build-dir]. Builds and ad hoc signs tcc-launcher.
# Installs nothing. The defaults below take TCC_LAUNCHER_* overrides.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out_dir="${1:-${here}/build}"
archs="${TCC_LAUNCHER_ARCHS:-arm64}"
ident="${TCC_LAUNCHER_ID:-local.tcc-launcher.notes-mcp}"
bin="${out_dir}/tcc-launcher"

mkdir -p "${out_dir}"

arch_flags=()
for a in ${archs}; do
  arch_flags+=(-arch "${a}")
done

cc -Wall -Wextra -Werror -O2 "${arch_flags[@]}" -o "${bin}" "${here}/tcc-launcher.c"
codesign -s - -i "${ident}" --force "${bin}"

echo "== codesign -dv"
codesign -dv "${bin}" 2>&1
echo "== codesign -d -r-"
codesign -d -r- "${bin}" 2>&1
echo "== sha256"
shasum -a 256 "${bin}"
echo "built: ${bin}"
