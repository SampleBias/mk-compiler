# Handoff — Gate G9b Checkpoint (Paused Mid-R2 Review)

Date: 2026-12-29
Branch pushed: `main` (also `gate/g9b-borrow-types`), based on PR #2 (`16c3b1a`, Gate G9a `5f2788b`)
Stage 0 pin: `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd` (`mk 0.16.0`, Go 1.27.5, LLVM 21.1.8)
Skill pin: `0b8d178d1d7536c4f88ad70295c857d90c322120` (`mk-lang` + `ut-mode-mk`)

## 1. Current Gate Status

| Gate | Status | Notes |
| --- | --- | --- |
| G0–G8.1 | passed | On `main` (`343275d` / PR #1) |
| G9a | passed | On `main` (`5f2788b` / PR #2); `evidence/G9a-mir.txt` |
| G9b | **active** (WIP checkpoint) | Implementation + all R1 repairs committed; 22/22 ledger rows pass; paused during R2 review with 3 edge cases open below |
| G9c | pending | Comptime (`const`, `gen`, E0901/E0907/E0908) |
| G10–G13 | pending | Codegen -> Runtime -> Stage 0 quick gate -> Self-host |

## 2. Verified Passing Checks on This Commit

Environment:
```sh
export MK_STAGE0=/home/user/mk-stage0/bundle/bin/mk-stage0
export MK_STAGE0_TREE=/home/user/mk-stage0/Mk-Lang
export MK_CACHE=/tmp/mk-compiler-stage0-cache
```

All commands below ran from `Mk-Compiler/` and exited `0`:
- `"$MK_STAGE0" fmt --check` — exit 0
- `"$MK_STAGE0" check` — exit 0
- `"$MK_STAGE0" test` — exit 0 (`33 passed, 0 failed`)
- `bash scripts/gate-smoke.sh` — exit 0 (`gate=pass`, `go_files=none`, reproducible build hash `ab1e49b45e5de95eee794b75e4591abe0bb1e8fbc4217e6913e21e1cb54833f9`)
- `bash scripts/gate-parse.sh` — exit 0 (`9/9 PASS`)
- `bash scripts/gate-check.sh` — exit 0 (`9/9 PASS`)
- `bash scripts/gate-mir.sh` — exit 0 (`10/10 PASS`)
- `bash scripts/gate-borrow.sh` — exit 0 (`22/22 PASS` across all frozen G9b rows)
- Stage 0 differential corpus (`tests/conformance/codes/*.mk` + `tests/soundness/**/*.mk`, 1,200 files): `95 exact`, `1,105 clean unsupported`, `0 false accepts`, `0 false rejects`, `0 mismatches`, `0 crashes`.
- Round-1 repair verification: all 13 Round-1 blockers and 7 non-blockers verified fixed (`29/29` targeted probes matched stage 0 exactly).

## 3. Open Findings From Round-2 Review (Fix Before Marking G9b Passed)

### [B1 — Blocker] Wildcard `_` match on a `Unique` enum by value does not consume the scrutinee (false accept)
- Location: `src/lower/lower.mk:708-710` (`Builder.LowerMatch`)
- Cause: `.Consume(place: scrut_place)` is only emitted inside `if arm.pattern is .Variant(...)`. Omitting `.Consume` on `.Wildcard` is intentional for `.Linear` enums (so `ScopeEnd` reports `E0402`), but for `.Unique` enums (e.g. carrying `mut T`), matching by value in a `_` arm moves/consumes the scrutinee in stage 0.
- Reproducer:
  ```mk
  enum E {
      A(r: mut i32)
      B
  }
  Use(e: E) {
      match e {
          .A(r) { *r += 1 }
          .B {}
      }
  }
  F(e: E) {
      match e {
          _ {}
      }
      Use(e)
  }
  ```
- Expected (stage 0): `E0401/flow`
- Observed (product): exit 0 (false accept)
- Fix: In `LowerMatch`, when `arm.pattern is .Wildcard(...)` and `deref_projs.Len() == 0 && typed.types.KindOf(scrut_ty) == .Unique`, emit `.Consume(place: scrut_place, span: arm.span)`. Keep `.Linear` unconsumed on `_` so `E0402` still fires.

### [N1 — Diagnostic mismatch] Function name in type position emits `E0207/names` instead of `E0301/types`
- Location: `src/resolve/resolve.mk:364-376` (`Resolver.ResolveType`)
- Cause: When `self.module_exact.Get(&name)` finds a `.Function`, it skips the `k == .Struct || k == .Enum` return and falls through to `self.module_folded.Get(&key)`, which finds `count == 1` (the function itself) and emits `E0207` ("incorrect spelling or casing").
- Reproducer:
  ```mk
  Foo() {}
  Bar(x: Foo) { _ = x }
  ```
- Expected (stage 0): `E0301/types`
- Observed (product): `E0207/names`
- Fix: When `self.module_exact.Get(&name)` matches a non-type module symbol (e.g. `.Function`), record the symbol or handle it in `check.mk` as `E0301/types` instead of falling through to folded-name spelling lookup.

### [N2 — Diagnostic mismatch] Folded/misspelled enum name in qualified match pattern emits `E0201/names` instead of `E0207/names`
- Location: `src/resolve/resolve.mk:489-500` (`Resolver.ResolveStmts`, `.Match` arm)
- Cause: Qualified pattern `EnumName.Variant` checks `self.module_exact.Get(&ename)` only and immediately pushes `E0201` on miss, skipping folded-name lookup.
- Reproducer:
  ```mk
  enum Color {
      Red
      Blue
  }
  F(c: Color): i32 {
      match c {
          color.Red { return 1 }
          _ { return 0 }
      }
  }
  ```
- Expected (stage 0): `E0207/names`
- Observed (product): `E0201/names`
- Fix: Fall back to `self.module_folded.Get(&key)` (emitting `E0207` when `count == 1`) before emitting `E0201`.

### Additional Audit Items Not Yet Completed Before Pause
- Full line-by-line `ut-mode-mk` bad-patterns and comment-rule pass across the entire G9b diff (partial read completed; no `.Must()`, `unsafe`, or `.go` files observed in read sections).
- Deeper adversarial fuzzing of `src/borrow/borrow.mk` (nested carrier structs, multi-level deref reborrows, mutual recursion SCCs, loop + `break`/`continue` linear + loan combinations, `into` + `from` interaction on same call).
- CLI entry-point checks on the built G9b binary (text and `--json` output, exit codes 0/1/2).

## 4. Exact Next Steps to Resume

1. Fix `[B1]`, `[N1]`, and `[N2]` above and add regression unit tests in `src/borrow/borrow.mk` and `src/resolve/resolve.mk` / `src/check/check.mk`.
2. Re-run `"$MK_STAGE0" fmt --check`, `"$MK_STAGE0" check`, `"$MK_STAGE0" test`, and all 5 gate scripts (`gate-smoke.sh`, `gate-parse.sh`, `gate-check.sh`, `gate-mir.sh`, `gate-borrow.sh`).
3. Run a fresh independent `ut-mode-mk` review pass covering adversarial differential probes, CLI entry-point checks, comment rules, and `bad-patterns.md`.
4. On `REVIEW PASS`:
   - Write `evidence/G9b-borrow.txt` (following `evidence/G9a-mir.txt` format).
   - Change Gate G9b status from `active` to `passed` in `docs/GATE-ROADMAP.md` and remove `docs/HANDOFF.md`.
   - Commit and push to `main`, then proceed to **Gate G9c** (`const` and `gen` compile-time evaluation).
