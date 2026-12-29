# Acceptance ledger

A row is `out` until its verification passes. Load and lex rows use fixture tests. Parse, name, and type rows compare acceptance and diagnostic codes with stage 0 at `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd`.

Floats, characters, raw and multi-line strings, the operator table, and lexical diagnostics have no row yet.

| row | stage | stage0 command | product command | status |
|---|---|---|---|---|
| load.normalize | load | n/a (no token dump) | `$MK_STAGE0 test` — src.load "CRLF and a lone CR become LF" | in |
| lex.empty | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "empty input is only EOF" | in |
| lex.keyword | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "a keyword is itself, then Term, then EOF" | in |
| lex.literal | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "names, underscore, integers, string, colon" | in |
| lex.comment | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "comments stop before the newline" | in |
| lex.punct | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "slice punctuation and one bad byte" | in |
| lex.term | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "a normalized line break ends the statement" | in |
| lex.answer | lex | n/a (no token dump) | `$MK_STAGE0 test` — src.lex "the answer fixture keeps every byte and the statement ends" | in |

G7 covers files with zero or more functions, optional `export`, named parameters and result types, and bodies containing simple bindings and returns of integer literals or names. Comments and whitespace are retained in the lexer tokens. Each parse row runs both commands with `scripts/gate-parse.sh`. Here `CODES` is the pinned stage 0 tree's `tests/conformance/codes` directory.

| row | stage | stage0 command | product command | status |
|---|---|---|---|---|
| parse.answer | parse | `$MK_STAGE0 check --json .lexfix/answer.mk` | `$MK_PRODUCT check --json .lexfix/answer.mk` | in |
| parse.at-name (E0101) | parse | `$MK_STAGE0 check --json $CODES/E0101_at_name.mk` | `$MK_PRODUCT check --json $CODES/E0101_at_name.mk` | in |
| parse.leading-zero (E0101) | parse | `$MK_STAGE0 check --json $CODES/E0101_leading_zero.mk` | `$MK_PRODUCT check --json $CODES/E0101_leading_zero.mk` | in |
| parse.async (E1204) | parse | `$MK_STAGE0 check --json $CODES/E1204.mk` | `$MK_PRODUCT check --json $CODES/E1204.mk` | in |
| parse.fn (E1205) | parse | `$MK_STAGE0 check --json $CODES/E1205.mk` | `$MK_PRODUCT check --json $CODES/E1205.mk` | in |
| parse.func (E1205) | parse | `$MK_STAGE0 check --json $CODES/E1205_func.mk` | `$MK_PRODUCT check --json $CODES/E1205_func.mk` | in |
| parse.semicolon (E1206) | parse | `$MK_STAGE0 check --json $CODES/E1206.mk` | `$MK_PRODUCT check --json $CODES/E1206.mk` | in |
| parse.let (E1207) | parse | `$MK_STAGE0 check --json $CODES/E1207.mk` | `$MK_PRODUCT check --json $CODES/E1207.mk` | in |
| parse.arrow (E1211) | parse | `$MK_STAGE0 check --json $CODES/E1211.mk` | `$MK_PRODUCT check --json $CODES/E1211.mk` | in |

G8 covers straight-line functions with named parameters and locals, `bool`, `int`, `i32`, `i64`, and `u8` values, and explicit or implicit `void` results. Values can be integer literals, boolean literals, or a parameter or local. A local becomes visible after its initializer. Receiver syntax, the hosted entry signature, prelude values, and bodies that fall through with a non-void result are outside the slice. The comparison checks unknown names, name collisions, spelling, unused locals, return types, and integer literal range. It reports one diagnostic per rejected file in this slice. Run `scripts/gate-check.sh` to compare the rows.

| row | stage | stage0 command | product command | status |
|---|---|---|---|---|
| check.scalars | types | `$MK_STAGE0 check --json .checkfix/scalars.mk` | `$MK_PRODUCT check --json .checkfix/scalars.mk` | in |
| resolve.unknown-value (E0201) | names | `$MK_STAGE0 check --json $CODES/E0201.mk` | `$MK_PRODUCT check --json $CODES/E0201.mk` | in |
| resolve.duplicate-function (E0206) | names | `$MK_STAGE0 check --json $CODES/E0206.mk` | `$MK_PRODUCT check --json $CODES/E0206.mk` | in |
| resolve.folded-use (E0207) | names | `$MK_STAGE0 check --json .checkfix/folded-use.mk` | `$MK_PRODUCT check --json .checkfix/folded-use.mk` | in |
| check.unused-local (E0208) | types | `$MK_STAGE0 check --json $CODES/E0208.mk` | `$MK_PRODUCT check --json $CODES/E0208.mk` | in |
| check.implicit-widening (E0301) | types | `$MK_STAGE0 check --json $CODES/E0301.mk` | `$MK_PRODUCT check --json $CODES/E0301.mk` | in |
| check.boolean-mismatch (E0301) | types | `$MK_STAGE0 check --json .checkfix/boolean-mismatch.mk` | `$MK_PRODUCT check --json .checkfix/boolean-mismatch.mk` | in |
| check.missing-value (E0301) | types | `$MK_STAGE0 check --json .checkfix/missing-value.mk` | `$MK_PRODUCT check --json .checkfix/missing-value.mk` | in |
| check.literal-range (E0303) | types | `$MK_STAGE0 check --json $CODES/E0303_literal.mk` | `$MK_PRODUCT check --json $CODES/E0303_literal.mk` | in |

G9a covers scalar expressions (grouping, unary `-`/`!`/`~`, binary arithmetic/wrapping/bitwise/shift/comparison/short-circuit `&&`/`||`, and direct same-file calls), typed and uninitialized local declarations (`x: T`, `x: T = e`, `var x: T`), assignments (`=`, `+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `|=`, `^=`, `<<=`, `>>=`, `+%=`, `-%=`, `*%=`), `_ = expr`, `void` call statements, `if`/`else if`/`else`, `for`/`for cond`/`break`/`continue`, nested `{ ... }` block scopes, definite-return checking (`E0805`), typed CFG MIR lowering with validation (`src.mir`, `src.lower`), and MIR dataflow checks (`src.borrow`: `E0403` definite initialization and `E0404` immutability). Run `scripts/gate-mir.sh` to compare the rows.

| row | stage | stage0 command | product command | status |
|---|---|---|---|---|
| mir.control-flow | mir | `$MK_STAGE0 check --json .mirfix/control-flow.mk` | `$MK_PRODUCT check --json .mirfix/control-flow.mk` | in |
| check.dropped-value (E0209) | types | `$MK_STAGE0 check --json $CODES/E0209.mk` | `$MK_PRODUCT check --json $CODES/E0209.mk` | in |
| check.arg-count (E0304) | types | `$MK_STAGE0 check --json $CODES/E0304.mk` | `$MK_PRODUCT check --json $CODES/E0304.mk` | in |
| check.bad-operator (E0308) | types | `$MK_STAGE0 check --json $CODES/E0308.mk` | `$MK_PRODUCT check --json $CODES/E0308.mk` | in |
| check.neg-unsigned (E0303) | types | `$MK_STAGE0 check --json .mirfix/neg-unsigned.mk` | `$MK_PRODUCT check --json .mirfix/neg-unsigned.mk` | in |
| check.nonbool-cond (E0301) | types | `$MK_STAGE0 check --json .mirfix/nonbool-cond.mk` | `$MK_PRODUCT check --json .mirfix/nonbool-cond.mk` | in |
| check.missing-return (E0805) | types | `$MK_STAGE0 check --json $CODES/E0805.mk` | `$MK_PRODUCT check --json $CODES/E0805.mk` | in |
| parse.break-outside (E0101) | parse | `$MK_STAGE0 check --json .mirfix/break-outside.mk` | `$MK_PRODUCT check --json .mirfix/break-outside.mk` | in |
| mir.uninit-read (E0403) | borrow | `$MK_STAGE0 check --json $CODES/E0403.mk` | `$MK_PRODUCT check --json $CODES/E0403.mk` | in |
| mir.assign-immutable (E0404) | borrow | `$MK_STAGE0 check --json $CODES/E0404.mk` | `$MK_PRODUCT check --json $CODES/E0404.mk` | in |
