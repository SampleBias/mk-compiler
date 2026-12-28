#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/compare-check.sh"

run_cases <<'CASES'
package .checkfix/scalars.mk accept
stage0 tests/conformance/codes/E0201.mk E0201/names
stage0 tests/conformance/codes/E0206.mk E0206/names
package .checkfix/folded-use.mk E0207/names
stage0 tests/conformance/codes/E0208.mk E0208/types
stage0 tests/conformance/codes/E0301.mk E0301/types
package .checkfix/boolean-mismatch.mk E0301/types
package .checkfix/missing-value.mk E0301/types
stage0 tests/conformance/codes/E0303_literal.mk E0303/types
CASES
