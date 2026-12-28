# mk-compiler

The Mk compiler, written in [Mk](https://github.com/zerodayokay/Mk-Lang). **This project is in stealth.**

This is a heavy project. [Mk](https://github.com/zerodayokay/Mk-Lang) 0.16 is a native systems language: no garbage collector, ownership checked from signatures, and allocation, errors, and I/O written in the source. The compiler that defines that language today is stage 0. At the pin in [SPEC.lock](SPEC.lock) it is 3,325 Go files and 961,091 lines, with a standard library of about 700,000 lines and a large conformance suite. This repository implements that compiler again, in Mk, one gate at a time: load, lex, parse, names, types, MIR, borrow checking, compile-time evaluation, monomorphization, LLVM IR, and a link. The finish line is a program that compiles its own source.

**G8 passed.** Build with `"$MK_STAGE0" build -o ./mk` and run `./mk check [--json] FILE` to parse, resolve names, and check scalar types in the fixture grammar. The [acceptance ledger](docs/ACCEPTANCE.md) lists the cases verified against stage 0. The [gate roadmap](docs/GATE-ROADMAP.md) is the working plan. [SPEC.lock](SPEC.lock) pins the toolchain.

The compiler this repository builds is an Mk 0.16 program. It compiles Mk. The goal is self-host: that program compiles its own source, and compiling it again is a fixed point (gate G13).

[zerodayokay/Mk-Lang](https://github.com/zerodayokay/Mk-Lang) at `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd` is stage 0. It is the Go compiler that builds our Mk source until self-host, and it is the oracle for what a program means. We do not develop the product in that tree.

The program-writing skill is installed at `~/.grok/skills/mk-lang` from [SampleBias/mk-skill](https://github.com/SampleBias/mk-skill) commit `09c670aeed217dc1fc678510dd4855135dbe4a56`. The compiler's own source follows that skill.

## Roadmap

Gates run in order. Detail, entry conditions, and evidence are in [docs/GATE-ROADMAP.md](docs/GATE-ROADMAP.md).

| Gate | Work | Status |
|---|---|---|
| G0–G5 | Plan, stage 0 toolchain, baseline, skeleton, smoke, acceptance ledger | passed |
| G6 | Load a file and lex a fixture slice | passed |
| G7 | Parse functions, parameters, and simple statements | passed |
| G8 | Resolve names and check scalar types | passed |
| G9 | Lower to MIR, borrow-check, evaluate comptime | next |
| G10 | Emit LLVM IR and link one program | pending |
| G11 | Compile the `std` surface a hello world needs | pending |
| G12 | Run stage 0's quick gate on this host | pending |
| G13 | Self-host: the compiler builds itself twice, and the two binaries match | pending |

Incrementality, GPU, a native dev backend, and release builds stay closed until G13. The distance from the current checker to that fixed point is most of a compiler: ownership, compile-time execution, code generation, and the runtime this source will need in order to build itself.
