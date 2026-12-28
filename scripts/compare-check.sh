#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

MK_STAGE0="${MK_STAGE0:-/home/s4mpl3bi4s/.local/mk-stage0/mk}"
MK_STAGE0_TREE="${MK_STAGE0_TREE:-/home/s4mpl3bi4s/Mk-Lang}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [[ -z "${MK_PRODUCT:-}" ]]; then
  MK_PRODUCT="$work/mk"
  "$MK_STAGE0" build -o "$MK_PRODUCT" >&2
fi

printf 'stage0=%s\nproduct=%s\n' "$MK_STAGE0" "$MK_PRODUCT"
printf 'Commands: STAGE0 check --json FILE and PRODUCT check --json FILE\n'
printf 'FILE | EXPECTED | STAGE0 (EXIT) | PRODUCT (EXIT) | RESULT\n'

compare() {
  local label=$1 file=$2 expected=$3
  local oracle_exit=0 product_exit=0 oracle_codes product_codes expected_exit=1 result
  "$MK_STAGE0" check --json "$file" > "$work/stage0.json" || oracle_exit=$?
  "$MK_PRODUCT" check --json "$file" > "$work/product.json" || product_exit=$?
  oracle_codes=$(codes "$work/stage0.json")
  product_codes=$(codes "$work/product.json")
  if [[ "$expected" == accept ]]; then
    expected_exit=0
  fi
  result=FAIL
  if [[ "$oracle_codes" == "$expected" && "$product_codes" == "$expected" &&
        "$oracle_exit" == "$expected_exit" && "$product_exit" == "$expected_exit" ]]; then
    result=PASS
  fi
  printf '%s | %s | %s (%s) | %s (%s) | %s\n' \
    "$label" "$expected" "$oracle_codes" "$oracle_exit" "$product_codes" "$product_exit" "$result"
  [[ "$result" == PASS ]]
}

codes() {
  jq -ers '
    if length == 1 and (.[0].diagnostics | type) == "array" then
      .[0] as $report | $report.diagnostics
      | if length == 0 and $report.phase == null then "accept"
        else (map(.code) | join(",")) + "/" + $report.phase end
    else
      error("expected one JSON report with a diagnostics array")
    end
  ' "$1" 2>/dev/null || printf 'invalid JSON report'
}

run_cases() {
  local origin file expected path failed=0
  while read -r origin file expected; do
    case "$origin" in
      package) path="$file" ;;
      stage0) path="$MK_STAGE0_TREE/$file" ;;
      *) return 2 ;;
    esac
    compare "$file" "$path" "$expected" || failed=1
  done

  if [[ "$failed" == 0 ]]; then
    printf 'gate=pass\n'
  else
    printf 'gate=fail\n'
  fi
  return "$failed"
}
