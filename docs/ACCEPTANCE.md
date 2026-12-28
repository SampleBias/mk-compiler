# Acceptance ledger

A row is `out` until its product command passes. Status `in` means that fixture test passed. It does not mean a stage 0 token dump was compared: stage 0 has none, so the stage 0 command on these rows is `n/a (no token dump)`. A later row that names two error-code commands stays `out` until both commands agree. Stage 0 is `b8fe652fa9153a7ceb4bcf3c7c3aa1e8c32137cd`.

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
