# Contracts

Four pins. A compiler change is judged against these, and against the gate it names.

| Contract | Where |
|---|---|
| Writing and reviewing Mk | Skill commit `0b8d178d1d7536c4f88ad70295c857d90c322120` (`mk-lang` and `ut-mode-mk`), from `SampleBias/mk-skill` |
| Stage 0 behavior | `stage0_commit` `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd` in `SPEC.lock`. Tree: `/home/s4mpl3bi4s/Mk-Lang` |
| Gates | `docs/GATE-ROADMAP.md` |
| Accepted language | `docs/ACCEPTANCE.md` |

The inner loop is `scripts/gate-smoke.sh`, added in commit `ce4255ef1fdbb7344276283f37f3879c2c4e2168`. `mk test` runs the package tests. Stage 0 builds the package until gate G13.
