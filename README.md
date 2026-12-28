# mk-compiler

The Mk compiler, written in Mk.

Status: **G6**. The package loads one source file and lexes the fixture slice named in the ledger. Those rows are `in` for the fixture tests. Stage 0 does not dump tokens, so the rows are not a code comparison. Gates: [docs/GATE-ROADMAP.md](docs/GATE-ROADMAP.md). Pin: [SPEC.lock](SPEC.lock). Ledger: [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md).

The compiler this repository builds is an Mk 0.16 program. It compiles Mk. The goal is self-host: that program compiles its own source, and compiling it again is a fixed point (gate G13).

[zerodayokay/Mk-Lang](https://github.com/zerodayokay/Mk-Lang) at `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd` is stage 0. It is the Go compiler that builds our Mk source until self-host, and it is the oracle for what a program means. We do not develop the product in that tree.

The program-writing skill is installed at `~/.grok/skills/mk-lang` from [SampleBias/mk-skill](https://github.com/SampleBias/mk-skill) commit `09c670aeed217dc1fc678510dd4855135dbe4a56`. The compiler's own source follows that skill.
