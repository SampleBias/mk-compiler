#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/compare-check.sh"

run_cases <<'CASES'
package .mirfix/control-flow.mk accept
stage0 tests/conformance/codes/E0209.mk E0209/types
stage0 tests/conformance/codes/E0304.mk E0304/types
stage0 tests/conformance/codes/E0308.mk E0308/types
package .mirfix/neg-unsigned.mk E0303/types
package .mirfix/nonbool-cond.mk E0301/types
stage0 tests/conformance/codes/E0805.mk E0805/types
package .mirfix/break-outside.mk E0101/parse
stage0 tests/conformance/codes/E0403.mk E0403/flow
stage0 tests/conformance/codes/E0404.mk E0404/flow
CASES
