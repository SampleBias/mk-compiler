# Mk compiler gate roadmap

**Approved.** G0 through G9a passed on 2026-12-29. G9b is next.

Amended the same day: the product is a compiler written in Mk. The earlier draft, which set the product language to Go, is replaced by section 4.

This is the framework we update. A gate is a check with an entry condition, a fixed piece of work, and an exit artifact. The next gate starts when the current gate's artifact exists and matches this file. We do not skip a gate because a later one looks more useful.

## 1. Ground truth

Measured on this machine on 2026-12-28. Pins are in `SPEC.lock`.

| Fact | Value |
|---|---|
| Language | Mk 0.16.0. Native systems language. No garbage collector. Ownership and borrowing are checked from signatures, with `from` and `into` where a signature must name a source or a store. Allocation, errors, and I/O are explicit. |
| Product | A compiler whose source is Mk 0.16. It compiles Mk. The finish line is gate G13: it compiles itself, and a second self-build matches the first. |
| Stage 0 | The existing compiler, written in Go: `zerodayokay/Mk-Lang` commit `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd`, described `v0.16.0-1-gb8fe652f`. Local tree: `/home/s4mpl3bi4s/Mk-Lang`, clean, tracking that commit. One Go binary, `cmd/mk`. Standard library only. No cgo. No `unsafe`. `go 1.27` in `go.mod`. |
| What stage 0 is for | It compiles our Mk source until G13. It is the semantic oracle. We do not add product features to it. |
| Size of stage 0 | 3,325 Go files and 961,091 Go lines under `internal/`, `cmd/`, `tools/`, and `std/`. `std/` is 699,923 lines of Go, Mk, and Markdown. `doc/` is 92,368 lines. `tests/` is 123,132 lines. The standard library and the runtime are already Mk. The compiler pipeline around them is Go. |
| Back ends in stage 0 | Textual LLVM IR, then `clang`, then `lld`. LLVM 21 or newer. Eligible dev (`-O0`) x86-64 packs can skip `clang` and emit ELF or COFF from MIR in `internal/native`. GPU: SPIR-V 1.6 in Go, HLSL SM 6, DXIL when `dxc` is present. The product uses the same external LLVM tools. GPU and the native dev backend are gates P1 and P2, after self-host. |
| This host | `clang` 23.1.5. `ld.lld` 23.1.5. `rustc` 1.97.0. Go is not installed. `mk` is not on `PATH`. Zig is not installed. |
| Stale fork | `SampleBias/Mk-Lang` is a fork of upstream, last commit `7d05aef3821b` on 2026-11-27. It is behind stage 0. It is not the product. |
| Skill | `SampleBias/mk-skill` commit `09c670aeed217dc1fc678510dd4855135dbe4a56`, installed at `~/.grok/skills/mk-lang`. It is the contract for the compiler's Mk source and for Mk tests. |

The commit subject at the stage 0 pin is "Known limits: a scheduler test on an overloaded Linux, and std.fs over a pending removal". Stage 0 documents failures of its own. Gate G2 records those failures. We do not treat them as defects in the product.

## 2. What the product compiler must accept

The language is defined by stage 0, in this order when two texts disagree:

1. Behavior of stage 0 at `stage0_commit`, on the tests it judges.
2. `doc/reference.md`, `doc/grammar.md`, `doc/memory.md`, and `doc/errors.md` at that commit.
3. Verdict-marked Mk blocks in `doc/`. Stage 0's `internal/corpus` compiles them.
4. `tests/conformance` (one unit per error code and memory rule), `tests/soundness` (borrow-checker witnesses and mutants), `tests/programs` (whole programs and expected output).

The product does not have to accept the whole language on the first gate. `docs/ACCEPTANCE.md` (created at G5) lists features. A row is `out` until a gate shows the product agrees with stage 0 on that row. A row is `in` after that. Self-host (G13) requires every feature used by this repository's `.mk` files to be `in`.

Agreement with stage 0 means:

| Check | Match |
|---|---|
| `check` on a file in an `in` row | Same accept or reject. On reject, the same error code. The prose may differ. |
| A program in an `in` row | Same stdout, stderr, and exit code. The executable bytes may differ. |
| An `in` row that stage 0 itself fails, labeled `oracle-known` at G2 | The product is not required to match that failure. The row stays `out` until stage 0 is clean or the row is retired. |

A product change that flips an `in` row is a regression. The product adds no syntax and no semantic rule. Mk 0.16 is the language.

Two sets of Mk stay distinct:

| Set | Rule |
|---|---|
| Source of the product | Any Mk 0.16 that stage 0 accepts. Stage 0 is a full compiler, so the compiler we write may use the full language from the first line. |
| Language the product accepts | Starts empty. Grows one slice per gate. G13 is the slice that includes the product's own source. |

Language rules the product implements, from `doc/rationale.md` at the pin:

| Rule | Compiler consequence |
|---|---|
| No lifetime parameters | Loans live on values. Exported signatures write `from` and `into`. Private functions may omit them. Inference stops at the module edge. |
| No destructors, no unwinding | Linear values are consumed on every path. `Panic` ends the process. Cleanup is `defer` and `onerr`, written in the source. |
| No hidden allocation | A function allocates only when a parameter can reach an allocator (`&Arena`, `&Alloc`, `&Heap`, or a value that holds one). The product's own source obeys this. |
| Errors are `E!T` | The set is in the signature. Payloads are plain data. A `str` in an error is static (E0605). |
| Overflow traps in every profile | Wrapping is `+%`, `-%`, `*%`. Debug and release agree. |
| Comptime is ordinary Mk | `const` initializers and `gen` run the MIR evaluator. Fuel is counted in MIR steps. I/O, syscalls, and bodiless `extern` are refused (E0901). |
| One syntax after 0.16 | The skill states that 0.16 is the last planned syntax change. This program adds no syntax. |

Targets stage 0 claims: Windows x86-64, Linux x86-64, Linux AArch64, macOS Apple silicon, freestanding x86-64. This host witnesses Linux x86-64. Other targets stay unwitnessed until a later gate names a machine.

The runtime and `std` are Mk source in stage 0. The product compiles them. It does not keep a permanent link against object files that stage 0 produced. Until gate G11, product tests are `check` tests: accept, reject, and error code. G11 is the first gate whose programs print.

## 3. Stage 0, and the pipeline the product implements

Source: `doc/compiler.md` at the pin. Section 3.1 through 3.6 describe the Go compiler we use as stage 0. Section 3.7 is the product, written in Mk, implementing those stages in gate order.

A stage 0 stage is owned by one Go package. `internal/archtest/dag.go` lists the allowed imports. `TestPackageDAG` fails on any other edge. The product does not import those packages. It reimplements the behavior.

### 3.1 Pipeline

Modules compile in import order. Modules whose imports are done run in parallel. Inside a module, files and functions run in parallel where the stage allows.

| Stage | Stage 0 package | Output | Product gate |
|---|---|---|---|
| 1 Load | `driver` | Module graph, sources, normalized line endings. E0202, E0205. | G6 |
| 2 Parse | `syntax` | Syntax tree plus a token list that keeps comments and whitespace. E01xx, E12xx. | G7 |
| 3 Resolve | `resolve` | Binding of every name, per module. E02xx. | G8 |
| 4 Generate | `gen` | Items from `gen` lines, parsed back into the module. Resolve runs again. E0903–E0906. | G9 |
| 5 Signatures | `check` | Types, flows, shapes, impl table. E03xx, E07xx, E0907, E0908. | G8, then G9 for comptime |
| 6 Bodies | `check`, then `lower` | Typed bodies, then MIR for each function, test, and const initializer. | G9 |
| 7 Ownership | `borrow` | Moves, linear values, loans. E04xx–E06xx. | G9 |
| 7b Interface | `iface` | Module interface and per-item read sets, written to the cache. | G14, after self-host |
| 8 Instances | `mono` | Monomorphic MIR from roots. Deduplicated by content. E0701, E0708. | G10 |
| 8.5 GPU | `gpuir`, `spirv`, `hlsl`, `toolchain` | GPUIR, uniformity, SPIR-V 1.6, HLSL, DXIL when `dxc` exists. E1301–E1306. | P1, after G13 |
| 9 Codegen | `codegen` | LLVM IR text per object pack. | G10 |
| 10 Link | `toolchain` | `clang` produces objects. `lld` links the executable. | G10 |

`mk check` runs stages 1–7b and the instance-limit walk of stage 8. It emits no code. `mk check` and `mk build` accept the same programs, with the E0411 exception documented in `doc/compiler.md`. The product's `check` and `build` follow that split once both exist. Through G9, the product command is `check` only.

C import (`import c.x`) runs Clang before stage 2 of the package's own modules. System views (`internal/sysview`) are pre-generated bindings embedded in the stage 0 binary. The product grows C import only when an `in` row needs it. The compiler's own source does not need C import to reach G13.

The stage rule: stage 5 may evaluate only bodies from modules that have already passed stage 7. Same-module entry stops with E0908. In stage 0, `check` calls the evaluator only through the interface in `types`, and the driver implements that interface with `eval`. The product keeps the same rule: the signature pass cannot enter a body of the module being checked.

### 3.2 One producer per fact

The product keeps one producer per fact. The producer is Mk code in this repository, in the stage's module.

| Fact | Producer |
|---|---|
| Syntax and trivia | Parser |
| Name meaning | Resolver |
| Expression type | Checker, stage 6 |
| Size, alignment, ABI class, `Send`, `Share` | Shape pass, stage 5 |
| Moves, linear state, loans | Borrow pass on MIR |
| Private flows with no written clause | Loan pass, callees before callers |
| Const values | Evaluator |
| Instances | Monomorphizer |
| Fixes | A later gate. `mk fix` is not on the path to G13. |

### 3.3 Intermediate representations

| IR | Role |
|---|---|
| Syntax tree | Typed tree plus trivia. The formatter and `mk fix` print it back. The product parser keeps enough trivia to report spans and codes. Formatting is a later gate. |
| MIR | Typed CFG. Input to moves, loans, eval, instances, and codegen. `defer` and `onerr` are copied onto exit edges. Fuel counts MIR steps. |
| GPUIR | After G13, gate P1. |
| LLVM IR | Text emitted by Mk code. The product does not link against LLVM. |

Stage 0's evaluator memory is a byte array per allocation in the target layout. Floats use a canonical NaN. Math is Mk code from `std`, so the host libm is not a result source. The product's evaluator, when G9 adds it, follows those rules. Until G9, the product does not evaluate `const` bodies.

### 3.4 LLVM and the native dev backend

Stage 0 finds tools in this order: `--llvm`, `MK_LLVM`, a bundle's `../llvm/bin` next to the `mk` executable when that directory has both `clang` and the linker, the platform's usual install location, then `PATH`. The product uses that order from G10 onward.

| Profile | Path |
|---|---|
| Dev, product, from G10 | LLVM IR text, then `clang -O0`, then `lld`. |
| Release, product | Gate P3, after G13. `clang -O3` and ThinLTO. |
| Native dev backend | Gate P2, after G13. Stage 0's `internal/native` is the behavioral reference for eligible x86-64 `-O0` packs. |

There is no C runtime in the link. Memory functions, stack probes, the task switch, and program entry are emitted as LLVM IR. The rest of the runtime is Mk in `std`, compiled by the product from G11 onward. Line tables exist in every profile once codegen claims debug info: DWARF on Linux.

ABI classification is checked against Clang per target. The product stores the class in the type's shape, as stage 0 does. G10's first slice is Linux x86-64 only.

### 3.5 Determinism

Stage 0's cache is content-addressed. A cold build and a warm build produce the same bytes. Two builds with different thread counts produce the same bytes.

The product's determinism gate is inside G13: binary B and binary C, both produced by the Mk compiler from the same source, are byte-identical. Byte identity with a stage 0 executable is not required. Stage 0 and the product are different code generators.

A product patch that breaks B/C identity fails G13 even when the suite's stdout matches.

### 3.6 How stage 0 tests itself

`tools/gate` is a Go program in the stage 0 tree. It is not part of the product. `go run ./tools/gate -tier quick` runs, in order: build, test, linux, corpus, dogfood, timing, fuzz, and in the full tier apidiff.

Gate G2 runs a small stage 0 slice so we can trust early comparisons. Gate G12 runs the quick tier before we claim self-host. The product's own tests are Mk `test` blocks, run by `$MK_STAGE0 test` until G13, and by the product after G13.

### 3.7 Product architecture

The product is one Mk package in this repository.

| Item | Rule |
|---|---|
| Manifest | `mk: "0.16"`, the minimum the skill requires. |
| Source | `.mk` files only, under this package. A `.go` file in the package fails gate G4. |
| Entry | `export Main`, as the skill specifies. |
| Build until G13 | `$MK_STAGE0 build` produces the product binary. `MK_STAGE0` is the absolute path recorded at G1. |
| Binary name | `mk`. Scripts call stage 0 by `$MK_STAGE0` and the product by the path of the binary just built. |
| Version line | The product prints `source-language=mk` and the stage 0 commit it was built to match. G4 greps that line. |
| Modules | One module per stage in section 3.1, named by the stage (`parse`, `resolve`, `check`, `borrow`, `mir`, `llvm`). The bin root holds `Main` and wiring. |
| Errors | Each module exports one error set. `Main` returns that set or an exit status. |
| Memory | Allocators are parameters. The compiler source follows the skill. |
| LLVM | Mk code writes the IR text. `clang` and `lld` are processes. |

The first binary (G3) parses nothing. It prints the version line and exits 0. Each later gate adds one stage and the acceptance rows for that stage.

## 4. Decisions waiting for approval

Approval of this document means approval of these decisions. A different choice is an edit to this section before G1 starts.

| ID | Decision | Choice in this draft |
|---|---|---|
| D1 | What this repository is | The Mk compiler, written in Mk, plus the gates and evidence for building it. |
| D2 | Product language | Mk 0.16. The compiler source is Mk. The finish line is the self-host fixed point in G13. |
| D3 | Stage 0 | `/home/s4mpl3bi4s/Mk-Lang` at `b8fe652`, read-only. It bootstraps the product and judges behavior. `SampleBias/Mk-Lang` at `7d05aef` stays untouched. |
| D4 | First push, after approval | `README.md`, `SPEC.lock`, `.gitignore`, and `docs/GATE-ROADMAP.md`. No compiler source in that push. |
| D5 | Language implemented | Mk 0.16 as pinned. No new syntax. No new semantic rule. Rows move from `out` to `in`. They do not invent behavior. |
| D6 | Runtime | `std` stays Mk source. The product compiles the part it needs, starting at G11. Product binaries do not link stage 0 object files. |
| D7 | Codegen | LLVM IR text, then `clang`, then `lld`, from G10. The native dev backend and GPU emitters wait until after G13. |

### Why D2 is Mk, with a Go stage 0

The goal is a compiler written in Mk. Stage 0 already accepts the full language, so we can write that compiler in ordinary Mk and compile it with stage 0. That is the Rust and Zig bootstrap: a previous compiler builds the new one, then the new one builds itself.

A compiler written in Go, Rust, or Zig would be a different product. Those languages stay lesson sources in section 5. They are not the source language of this compiler.

We do not copy stage 0's Go into this repository. We do not patch stage 0 to grow the product.

### Where source lives

From G3, this repository holds the Mk package. Stage 0 stays at `stage0_local_tree`. The public product line is `https://github.com/SampleBias/mk-compiler`.

## 5. Rules taken from other compilers

Each rule is something we can check.

### From the Rust compiler

| Adopted rule | How we check it |
|---|---|
| Bootstrap. A previous compiler builds the next. `rustc` stage0 builds stage1, which builds stage2. | G1 produces stage 0. G3 builds the Mk compiler with stage 0 (binary A). G13: A builds B, B builds C. B and C match on the `in` rows and match each other byte for byte. |
| Borrow-check a typed mid-level IR. | The product borrow-checks MIR after lowering. Gate G9. The check does not move earlier than typed MIR. |
| Diagnostics are data, with stable codes. | On an `in` row, the product reports the same code as stage 0. New prose is allowed. A new code is not, unless stage 0 already has it. |
| Monomorphize, and bound the explosion. | E0708 stays: depth 64 along one chain, 100,000 instances per build root. Gate G10. |
| Tests define the language. | Stage 0's verdict blocks and conformance units are the suite. `docs/ACCEPTANCE.md` records which of them are `in`. |
| Coherence: one impl per type and interface. | The product's checker enforces it when that row turns `in`. |

Recorded non-adoption: `rustc`'s demand-driven query engine. The product uses the fixed stages in section 3.1, because compile-time evaluation must not cycle with the module being checked.

Recorded non-adoption: lifetime parameters, variance, `Pin`, procedural macros, `dyn` as a language type, unwinding. `doc/rationale.md` leaves these out. The product does not grow them.

### From the Go compiler

| Adopted rule | How we check it |
|---|---|
| One command, batch compilation, no compiler daemon. | The product is one `mk` process per invocation. |
| The compiler is written in the language it compiles, and a previous compiler bootstraps it. | The Go compiler did this (it left C). We do it from Go stage 0 to Mk. G13 is the witness. |
| Content-addressed identity. | G13's fixed point hashes source and output. Clocks and absolute paths are not inputs to the product binary's bytes. |
| Import graph is acyclic. A directory is a module. | E0205, when that row turns `in`. The product's own modules obey it from G3. |
| The standard library is the runtime, written in the language. | D6. G11 compiles the first `std` surface the suite needs. |

Recorded non-adoption for the product: implementing the compiler in Go. Stage 0 is already that compiler. This repository does not continue it.

Recorded non-adoption: a Go-style SSA backend as a third IR. The product has MIR and LLVM text. A native machine-code backend is gate P2.

### From the Zig compiler

| Adopted rule | How we check it |
|---|---|
| The compiler is written in the language. Self-host is the goal, and it waits until an oracle can build the compiler. | Stage 0 is that oracle. G13 is self-host. The gates between them are the slices. |
| Compile-time execution is the same language, with a fuel limit. | The product evaluator, at G9, interprets MIR. Host libm is not a result source. |
| Allocators are explicit. | The compiler's Mk source takes allocators as parameters. The skill is the review rule. |
| LLVM is a backend process. A direct backend can come later. | D7. G10 emits IR and runs `clang`. P2 is the direct backend. |

Recorded non-adoption: inferred error sets, `anytype`, and a program file that is the build system. Mk error sets are written in signatures. `pkg.mk` is data.

## 6. Gates

Status values: `pending`, `active`, `passed`, `blocked`, `closed`.

| Gate | Status | Exit artifact |
|---|---|---|
| G0 Framework | passed | `main` commit `cedad78`. Plan only. |
| G1 Stage 0 toolchain | passed | `evidence/G1-toolchain.txt` |
| G2 Stage 0 baseline | passed | `evidence/G2-baseline.txt` |
| G3 Product skeleton | passed | `pkg.mk`, `src/main.mk`, version line below |
| G4 Product smoke | passed | `scripts/gate-smoke.sh`, `evidence/G4-smoke.txt` |
| G5 Acceptance ledger | passed | `docs/ACCEPTANCE.md`, `docs/CONTRACTS.md` |
| G6 Load and lex | passed | `src/load`, `src/lex`, ledger rows for that slice |
| G7 Parse | passed | `evidence/G7-parse.txt`, ledger rows for the parse slice |
| G8 Names and types | passed | `src/resolve`, `src/check`, `evidence/G8-check.txt`, ledger rows for the names and types slice |
| G8.1 Cleanup and pre-G9 IR refactor | passed | `src/diag`, enum `lex.Kind` + `load.Span`/`SourceFile`, arena-indexed `Ast`/`Resolution`/`TypeTable`/`TypedFile`, `resolve -> check` order, `evidence/G8.1-ir-refactor.txt` |
| G9a Expressions, CFG, and MIR lowering | passed | `src/mir` (`Validate`, `Print`), `src/lower`, `src/borrow` (`E0403`/`E0404`), `scripts/gate-mir.sh`, `evidence/G9a-mir.txt` |
| G9b Structs, enums, refs, and MIR borrow | active | Structs/enums/refs/`match`, projected-place MIR, `src/borrow` moves/loans/flows (`E0401`–`E0604`), `scripts/gate-borrow.sh`, `evidence/G9b-borrow.txt` |
| G9 MIR, borrow, comptime | pending | Same E04xx–E06xx and the comptime codes on that slice (G9a MIR, G9b borrow/loans, G9c comptime/gen) |
| G10 Codegen | pending | One `Main` returning `int`, same exit code as stage 0 |
| G11 Runtime surface | pending | Hello world, same stdout as stage 0, `std` compiled by the product |
| G12 Stage 0 quick gate | pending | `evidence/G12-gate-report.json` |
| G13 Self-host | pending | `evidence/G13-fixed-point.txt` |
| G14 Incrementality | closed until G13 | Cache witness for one edit |
| P1 GPU | closed until G13 | One SPIR-V blob for a `gpu.ShaderOf` kernel |
| P2 Native dev backend | closed until G13 | One x86-64 dev pack emitted as ELF and linked by `lld` |
| P3 Release | closed until G13 | One `--release` binary via `clang -O3` and ThinLTO |

### G0 — Framework

Entry: an empty `mk-compiler` workspace and the local stage 0 tree.

Work:

1. Read stage 0's `doc/compiler.md`, `doc/rationale.md`, `doc/overview.md`, and `CONTRIBUTING.md`, and the installed skill.
2. Pin the commits in `SPEC.lock`.
3. Install the skill from GitHub into `~/.grok/skills/mk-lang`.
4. Create the public GitHub repository `SampleBias/mk-compiler`.
5. Record the product goal: the compiler is written in Mk, and G13 is the finish line.
6. Leave the push until this document is approved.

Exit: this file matches the tree. The remote exists and has no compiler history from us. The skill's `SKILL.md` name is `mk-lang`.

Record: pushed to `https://github.com/SampleBias/mk-compiler` `main` as `cedad78` on 2026-12-28. That commit contains the plan and no compiler source.

Stop rule: do not install Go, do not build stage 0, and do not add Mk compiler source during G0.

### G1 — Stage 0 toolchain

Entry: G0 approved, including D1–D7.

Work, on this machine, in `/home/s4mpl3bi4s/Mk-Lang` at the pin:

1. Install Go 1.27 or newer. Record `go version`.
2. Confirm `clang` and `ld.lld` are 21 or newer. This host already has 23.1.5. Record both version lines.
3. `go build -o` a path outside this repository, `./cmd/mk`, from the stage 0 tree. The binary is a witness. It is not committed.
4. Run it with `version` and store the full output.
5. Compile and run stage 0's README hello-world program with that binary. Store stdout and the exit code.
6. Record the absolute path as `MK_STAGE0`.

Exit: `evidence/G1-toolchain.txt` contains the version records, the hello-world command, stdout, exit code 0, and the `MK_STAGE0` path.

Record: `evidence/G1-toolchain.txt` on 2026-12-28. `MK_STAGE0` is `/home/s4mpl3bi4s/.local/mk-stage0/mk`. Go is `go1.27.5 linux/amd64`. `clang` and `ld.lld` are 23.1.5. Stage 0 prints `mk 0.16.0 commit b8fe652fa915` and finds LLVM 23.1.5 at `/usr/bin`. The README program exited 0 and printed `hello Ada (admin), visit #42`.

Stop rule: a failed build is a G1 failure. We fix the toolchain. We do not edit stage 0.

### G2 — Stage 0 baseline

Entry: G1 artifact exists.

Work, on the untouched pin, using `$MK_STAGE0`:

1. `go test -p 2 ./internal/archtest` from the stage 0 tree.
2. `$MK_STAGE0 corpus --only "doc/overview.md:*"` from the stage 0 tree.
3. One program from `tests/programs` that stage 0's own test names. Record the path and the result.
4. Read the pin's known-limits note. List any test this host sees fail. Label each line `oracle-known` or `host-new`.

Exit: `evidence/G2-baseline.txt` with commands, pass or fail, and the labeled list. `host-new` failures block G3 until they are explained as environment.

Record: `evidence/G2-baseline.txt` on 2026-12-28. `go test ./internal/archtest` passed. `mk corpus --only "doc/overview.md:*"` passed 51 of 51. `TestPrograms/hello.mk` passed its four Linux cases and skipped its Windows cases because this host is `linux/amd64`. No `host-new` failure. The pin's scheduler and `std.fs` limits were not in this slice.

Stop rule: do not edit stage 0 to make G2 green.

### G3 — Product skeleton

Entry: G2 has no unexplained `host-new` failure.

Work, in this repository:

1. Add one Mk package with `mk: "0.16"` and `export Main`, using the layout the skill's `mk new` writes.
2. `Main` prints one line containing `source-language=mk` and `stage0=b8fe652fa915`, then returns success.
3. Build it with `$MK_STAGE0 build`. Run the binary.

Exit: the command, the stdout, and exit code 0 are written under G3 in this file in the same change that adds the package.

Record: `mk new` refuses an existing directory, so the two files it writes sit at the repository root. The package name and the bin name are `mk`. On 2026-12-28:

```sh
/home/s4mpl3bi4s/.local/mk-stage0/mk fmt
/home/s4mpl3bi4s/.local/mk-stage0/mk fmt --check
/home/s4mpl3bi4s/.local/mk-stage0/mk build -o /tmp/mk-g3/mk
/tmp/mk-g3/mk
```

Stdout: `source-language=mk stage0=b8fe652fa915`. Stderr empty. Exit code 0. `fmt --check` exited 0. The package does not parse Mk.

Stop rule: no `.go` files. No copy of the stage 0 tree. The package does not parse Mk yet.

### G4 — Product smoke

Entry: G3's binary runs.

Work: add `scripts/gate-smoke.sh`. It stops on the first failure.

1. Build the product with `$MK_STAGE0 build`.
2. Run the binary. Require `source-language=mk` and `stage0=b8fe652fa915` on stdout.
3. Fail if the package contains a `.go` file.
4. Build twice in two directories and record both hashes. They may differ at G4, because stage 0's determinism witness is G12 and the product's is G13. The script stores the hashes and does not require they match yet.

Exit: `evidence/G4-smoke.txt` shows the required version line and exit code 0.

Record: `scripts/gate-smoke.sh` on 2026-12-28. Stdout was `source-language=mk stage0=b8fe652fa915`. `run_exit=0`. No `.go` file in the package. The two build hashes were equal: `64dd1795f2def0b547dd1d42df0a55bd524c4d229006b56fd4fada03bc2c55f1`. Equality is recorded and not required.

### G5 — Acceptance ledger and contracts

Entry: G4 is green.

Work:

1. `docs/ACCEPTANCE.md` with columns `row`, `stage`, `stage0 command`, `product command`, `status`. Every status is `out`. No row is `in`.
2. `docs/CONTRACTS.md` with four pointers: the skill commit, `stage0_commit`, this roadmap, and `docs/ACCEPTANCE.md`.

Exit: both files exist and name `stage0_commit` and `skill_commit`.

Record: `docs/ACCEPTANCE.md` has the five columns and no `in` row. `docs/CONTRACTS.md` names skill `09c670aeed217dc1fc678510dd4855135dbe4a56`, stage 0 `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd`, this roadmap, the ledger, and smoke commit `ce4255ef1fdbb7344276283f37f3879c2c4e2168`.

### G6 — Load and lex

Entry: G5 is in the tree.

Work: Mk modules for loading a file and producing tokens for a declared slice of the grammar. Tests are `test` blocks run by `$MK_STAGE0 test`. Fixtures are small `.mk` files whose expected token kinds are written in the test, because stage 0 does not dump tokens.

Exit: the new tests pass. `docs/ACCEPTANCE.md` gains load/lex rows. Those rows stay `out` for stage 0 code comparison. They are `in` for the fixture tests. The smoke script still passes.

Stop rule: the slice is the tokens the tests name. The lexer does not grow past the fixtures in this gate.

Record: on 2026-12-28, from this repository:

```sh
/home/s4mpl3bi4s/.local/mk-stage0/mk fmt --check
/home/s4mpl3bi4s/.local/mk-stage0/mk test
scripts/gate-smoke.sh
```

`fmt --check` exited 0. `mk test` reported 8 passed, 0 failed: seven `src.lex` tests and `src.load` "CRLF and a lone CR become LF". The answer fixture is `.lexfix/answer.mk` (21 tokens, and concatenating the token text gives the file bytes). Smoke printed `gate=pass`. Both build hashes were `64dd1795f2def0b547dd1d42df0a55bd524c4d229006b56fd4fada03bc2c55f1`.

The 39 keywords include `ensures`. A keyword's kind is its spelling. Term is in the token list. An unclosed one-line string stays `Str`. Punctuation named by the tests is `( ) [ ] { } , : :=`. One unknown byte, including `/` that does not start a comment, is one `Bad` token. Floats, characters, raw and multi-line strings, the operator table, and lexical diagnostics are outside the slice. The ledger rows are `in` for these fixture tests. Stage 0 has no token dump, so the rows are not a code comparison. Stage 0 was not modified.

### G7 — Parse

Entry: G6 tests pass.

Work: a parser for the fixture language, then a comparison slice of stage 0 conformance files whose expected code is E01xx or E12xx.

The product and `$MK_STAGE0 check --json` must report the same error code on each file in the slice. Files stage 0 accepts in the slice, the product accepts.

Exit: `docs/ACCEPTANCE.md` marks those rows `in`. `evidence/G7-parse.txt` lists each file, both codes, and the result.

Record: `src.parse` produces function, parameter, and statement nodes that point back to tokens. The product runs one file through `check [--json] FILE`. All nine rows in the [G7 evidence](../evidence/G7-parse.txt) matched stage 0 on acceptance, diagnostic codes, and exit status. Package formatting, front-end checks, 12 tests, and the build smoke check passed.

### G8 — Names and types

Entry: G7 rows are `in`.

Work: resolve names and check types for a declared subset. Compare E02xx and E03xx with stage 0 on that subset. The subset is listed in the ledger before the implementation change, so the gate's size is fixed first.

Exit: those rows are `in`. A file outside the subset is still `out`, and the product may reject it with a single `unsupported` diagnostic that is never compared to stage 0.

The G7 binary accepted all eight rejection cases in the G8 ledger. The G8 binary matched stage 0 on acceptance, diagnostic codes, phases, and exit status for all nine rows in `scripts/gate-check.sh`. `src.resolve` records which declaration each value name refers to. `src.check` records scalar types by token index. The nine G7 comparisons, package formatting, front-end checks, 19 package tests, and the build smoke check passed. Backfilled witness recorded in `evidence/G8-check.txt`.

### G8.1 — Cleanup and pre-G9 IR refactor

Entry: G8 rows are `in`.

Work: prepare the frontend data structures for MIR lowering, borrow checking, and multi-file compilation without expanding or regressing the G8 acceptance ledger.

1. Record the missing `evidence/G8-check.txt` baseline, remove the 29 unreferenced `.parsefix/*.mk` scratch files, and advance the `SPEC.lock` / `docs/CONTRACTS.md` skill pin from `09c670aeed217dc1fc678510dd4855135dbe4a56` to `0b8d178d1d7536c4f88ad70295c857d90c322120` (adding `ut-mode-mk`).
2. Add `src/load` `Span`, `Position`, and `SourceFile` with O(log N) line/byte-column lookup (`Slice.Search`), and `src/diag` `Phase`/`Diagnostic`/`DiagList` with earliest-phase selection.
3. Replace string `lex.Token.kind` and per-token `a.Dup` copies with `enum Kind` + zero-copy `load.Span`.
4. Replace token-index-keyed maps with dense arena-indexed pools (`parse.Ast`, `resolve.Resolution` with lexical scope chain and `Symbol.mutable`, `check.TypeTable` + `check.TypedFile`).
5. Run `resolve.File` before `check.File` directly from `src/main.mk`, matching section 3.1 and stage 0 phase order, and keep explicit tests for uppercase radix prefixes (`0X`/`0O`/`0B` -> `E0101`).

Exit: `evidence/G8.1-ir-refactor.txt` records `mk fmt --check`, `mk check`, `mk test`, `scripts/gate-smoke.sh`, `scripts/gate-parse.sh`, `scripts/gate-check.sh`, entry-point runs, and independent `ut-mode-mk` review pass.

Record: `evidence/G8.1-ir-refactor.txt` on 2026-12-28. All 22 package tests, `mk fmt --check`, `mk check`, `scripts/gate-smoke.sh`, 9/9 `scripts/gate-parse.sh`, 9/9 `scripts/gate-check.sh`, entry-point runs, and round-2 independent `ut-mode-mk` review (`REVIEW PASS`, 0 open findings, diff verified unchanged) passed.

### G9a — Expressions, CFG, and MIR lowering

Entry: G8.1 rows are `in`.

Work: expand the frontend to scalar expressions and structured control flow, lower typed bodies to validated CFG MIR, and run MIR CFG dataflow for `E0403` (definite initialization) and `E0404` (immutability).

1. Freeze the 10-row G9a ledger in `docs/ACCEPTANCE.md` and `scripts/gate-mir.sh`, and record Red on the G8.1 binary against stage 0.
2. Expand `src/lex` with the scalar operator table (`+`, `-`, `*`, `/`, `%`, `+%`, `-%`, `*%`, `&`, `|`, `^`, `~`, `<<`, `>>`, `!`, `&&`, `||`, `==`, `!=`, `<`, `<=`, `>`, `>=`, compound assignments, and `++`/`--` `E0101` tokens) and add stable span sorting (`DiagList.Sort`) in `src/diag`.
3. Expand `src/parse`, `src/resolve`, and `src/check` with stage 0 precedence climbing, `Expr.Group` (rejecting out-of-slice record literals `()`, `(x)`, `(a: 1)`), direct calls (`E0304`), typed/uninitialized locals, assignments, `_ = expr`, `void` call statements (`E0209`), `if`/`else if`/`else`, `for`/`break`/`continue`, nested block scopes, 3-way folded-name ambiguity, stage 0 `sameOperandsOrGPU` untyped literal typing, operator typing (`E0308`/`E0303`/`E0301`), and definite-return checking (`E0805`).
4. Add `src/mir` (typed CFG `Body`/`Block`/`Stmt`/`Terminator`, `ScopeEnd`, `Validate` for M1/M2/M4/M5/M11/M12, deterministic `Print`), `src/lower` (short-circuit `&&`/`||`, loop/block `ScopeEnd`, constant literal `if` folding, materialized `_ = expr` reads), and `src/borrow` (reachable CFG forward fixpoint `must_init`/`may_init` emitting `E0403`/`E0404` in phase `flow`), wired into `src/main.mk`.

Exit: `evidence/G9a-mir.txt` records Red, Green (`mk fmt --check`, `mk check`, `mk test`, `scripts/gate-smoke.sh`, `scripts/gate-parse.sh`, `scripts/gate-check.sh`, `scripts/gate-mir.sh`), entry-point runs, and independent `ut-mode-mk` review pass.

Record: `evidence/G9a-mir.txt` on 2026-12-29. All 28 package tests, `mk fmt --check`, `mk check`, `scripts/gate-smoke.sh`, 9/9 `scripts/gate-parse.sh`, 9/9 `scripts/gate-check.sh`, 10/10 `scripts/gate-mir.sh` (exact span match vs stage 0), entry-point runs, and round-2 independent `ut-mode-mk` review (`REVIEW PASS` across 357 differential probes, 0 open blocking findings, candidate diff SHA-256 verified unchanged) passed.

### G9 — MIR, borrow, comptime

Entry: G8 rows are `in`.

Work, in this order, each with ledger rows written first:

1. Lower typed bodies to MIR.
2. Borrow-check MIR (E04xx–E06xx) on the soundness witnesses in the subset.
3. Evaluate `const` and `gen` under the stage rule (E0901, E0907, E0908, and the generator codes the subset uses).

Exit: those rows are `in`. Fuel step counts for the subset match stage 0 where stage 0's tests pin them.

### G10 — Codegen

Entry: G9 rows are `in`.

Work: monomorphize the subset (E0701, E0708). Emit LLVM IR text. Run `clang -O0` and `ld.lld`. The first program is `export Main` returning `int`, with no I/O and no `std` beyond what that program requires. Its exit code matches stage 0.

Exit: `evidence/G10-exit.txt` records both exit codes. The program row is `in`.

### G11 — Runtime surface

Entry: G10 passes.

Work: compile the `std` surface that stage 0's hello world needs. The product compiles that Mk source. The link line contains no object file built by stage 0. Hello-world stdout matches stage 0.

Exit: `evidence/G11-hello.txt` records both stdout streams and both exit codes. The hello-world row is `in`. The `std` files compiled are listed.

### G12 — Stage 0 quick gate

Entry: G11 passes. This gate judges stage 0 on this host. It does not change the product.

Work: from the stage 0 tree, run the quick tier. The linux step in `tools/gate` is a WSL step on Windows. On this Linux host, record any step the tool skips, with the tool's own reason.

```sh
go run ./tools/gate -tier quick
```

A partial report does not pass G12. If the run cannot finish, store what exists and add gate G12b with a bounded `-only` list. G13 stays blocked until G12 or G12b passes.

Exit: `evidence/G12-gate-report.json` and a five-line summary of pass, fail, and skip. Failures labeled `oracle-known` are listed again. A new failure blocks G13.

### G13 — Self-host

Entry: G12 passed, and every language feature used by this repository's `.mk` files is an `in` row. A script lists forms in those files and fails when one is missing from the ledger. That script runs as part of this gate.

Work:

1. `$MK_STAGE0` builds the product source. Call the binary A.
2. A builds the same source. Call the binary B.
3. B builds the same source. Call the binary C.
4. Run the `in` rows with A, with B, and with C.
5. Hash B and C.

Exit: `evidence/G13-fixed-point.txt` shows the `in` rows matching across A, B, C, and stage 0, and shows one hash for B and C. User-program bytes may differ from stage 0. A may differ in bytes from B, because A was code-generated by stage 0 and B was code-generated by the product.

That artifact is the goal of this program.

Stop rule: a mismatch opens a new gate. It does not edit stage 0, and it does not weaken an `in` row.

### Closed gates

G14 opens after G13. It records one edit, a warm rebuild, and which object changed. P1, P2, and P3 open after G13. Their exit artifacts are one SPIR-V file, one ELF object from the product's native backend linked by `ld.lld`, and one release binary whose log shows ThinLTO. DXIL stays optional on this host until `dxc` is installed.

## 7. How a later change moves

From G6 onward, every product change carries:

| Item | Required content |
|---|---|
| Name | One sentence: the slice or the defect |
| Stage | One row of section 3.1 |
| Ledger | The rows that move to `in`, written before the implementation if the slice is new |
| Red | The stage 0 command and the product command disagree, recorded before the fix |
| Green | `$MK_STAGE0 test` for the package, plus `scripts/gate-smoke.sh` |
| Boundary | Rows left `out` still produce `unsupported`, not a guessed code |

The product source stays Mk. Review uses the installed skill: allocators visible, errors in the signature, `mk fmt` clean for the declared minimum.

## 8. How this document is updated

An edit names a gate id in the commit subject: `gate: G7 parse slice`.

A passed gate stays passed. A regression opens a new id (`G7.1`, `G12b`). We do not rewrite a passed gate's exit artifact.

`SPEC.lock` changes when a gate says the stage 0 pin moved. Moving the pin records the old commit, the new commit, and a G2 diff. A silent fast-forward is a broken gate.

Status in section 6 is updated in the same commit that adds the exit artifact.

## 9. After approval

The approved sequence is:

1. Push this tree to `https://github.com/SampleBias/mk-compiler` (D4). No compiler source in that commit.
2. G1: install Go 1.27+, build stage 0, record `MK_STAGE0`.
3. G2 on that binary.
4. Stop and report G2 before G3 adds the first Mk file.

G0 through G8 are recorded. `scripts/gate-smoke.sh` builds and runs the product. `scripts/gate-parse.sh` and `scripts/gate-check.sh` compare the G7 and G8 slices with stage 0. The next gate is G9.
