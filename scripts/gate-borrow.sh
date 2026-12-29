#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/compare-check.sh"

run_cases <<'CASES'
package .borrowfix/types-and-loans.mk accept
stage0 tests/conformance/codes/E0301_reborrow.mk E0301/types
stage0 tests/conformance/codes/E0305.mk E0305/types
stage0 tests/conformance/codes/E0305_dot_variant.mk E0305,E0305,E0305/types
stage0 tests/conformance/codes/E0306.mk E0306/types
stage0 tests/conformance/codes/E0410_linear.mk E0410/types
stage0 tests/conformance/codes/E0412.mk E0412/types
package .borrowfix/use-after-move.mk E0401/flow
package .borrowfix/unconsumed-linear.mk E0402/flow
package .borrowfix/move-in-loop.mk E0405/flow
package .borrowfix/move-from-ref.mk E0409/flow
stage0 tests/conformance/codes/E0501.mk E0501/flow
package .borrowfix/write-borrowed.mk E0502/flow
package .borrowfix/move-borrowed.mk E0503/flow
package .borrowfix/read-mut-borrowed.mk E0504/flow
package .borrowfix/loan-escapes.mk E0505/flow
stage0 tests/conformance/codes/E0507.mk E0507/flow
package .borrowfix/mut-borrow-imm.mk E0508/flow
stage0 tests/conformance/codes/E0601.mk E0601/types
stage0 tests/conformance/codes/E0602.mk E0602/flow
stage0 tests/conformance/codes/E0603.mk E0603/flow
stage0 tests/conformance/codes/E0604.mk E0604/flow
CASES
