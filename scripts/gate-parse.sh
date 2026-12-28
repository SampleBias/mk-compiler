#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/compare-check.sh"

run_cases <<'CASES'
package .lexfix/answer.mk accept
stage0 tests/conformance/codes/E0101_at_name.mk E0101/parse
stage0 tests/conformance/codes/E0101_leading_zero.mk E0101/parse
stage0 tests/conformance/codes/E1204.mk E1204/parse
stage0 tests/conformance/codes/E1205.mk E1205/parse
stage0 tests/conformance/codes/E1205_func.mk E1205/parse
stage0 tests/conformance/codes/E1206.mk E1206/parse
stage0 tests/conformance/codes/E1207.mk E1207/parse
stage0 tests/conformance/codes/E1211.mk E1211/parse
CASES
