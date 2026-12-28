#!/usr/bin/env bash
# G4 smoke gate. Stops at the first failure.
# Builds the product with stage 0, checks the version line, rejects Go
# sources, then builds a second time and records both hashes.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

MK_STAGE0="${MK_STAGE0:-/home/s4mpl3bi4s/.local/mk-stage0/mk}"
if [[ ! -x "$MK_STAGE0" ]]; then
  echo "fail: MK_STAGE0 is not executable: $MK_STAGE0" >&2
  exit 1
fi

d1=$(mktemp -d)
d2=$(mktemp -d)
trap 'rm -rf "$d1" "$d2"' EXIT

echo "root=$root"
echo "MK_STAGE0=$MK_STAGE0"

echo "command: $MK_STAGE0 build -o $d1/mk"
"$MK_STAGE0" build -o "$d1/mk"
echo "build_1_exit=0"

echo "command: $d1/mk"
stdout=$("$d1/mk")
echo "run_exit=0"
echo "stdout=$stdout"
case "$stdout" in
  *source-language=mk*) ;;
  *) echo "fail: stdout lacks source-language=mk" >&2; exit 1 ;;
esac
case "$stdout" in
  *stage0=b8fe652fa915*) ;;
  *) echo "fail: stdout lacks stage0=b8fe652fa915" >&2; exit 1 ;;
esac

go_files=$(find . -name '*.go' -not -path './.git/*' -print)
if [[ -n "$go_files" ]]; then
  echo "fail: package contains a .go file" >&2
  echo "$go_files" >&2
  exit 1
fi
echo "go_files=none"

echo "command: $MK_STAGE0 build -o $d2/mk"
"$MK_STAGE0" build -o "$d2/mk"
echo "build_2_exit=0"
echo "hash_1=$(sha256sum "$d1/mk")"
echo "hash_2=$(sha256sum "$d2/mk")"
echo "gate=pass"
