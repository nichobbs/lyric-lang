# D1585: a pure-Lyric regex engine for `--target native`

**Status:** accepted.

## Context

`--target native` had no `Std.RegexHost`, so `lyric-validation` did not build natively (#10559). The alternatives were
PCRE2 loaded at run time or vendored into lyric-rt; the owner chose a pure-Lyric engine.

## Decision

1. `Std.RegexEngine` (`_kernel_native/regex_engine.l`) is a backtracking matcher over code points with .NET's syntax
   and rules: unnamed groups numbered before named ones, `\d` `\w` `\s` `\p{..}` from Unicode general categories
   (`lyric_char_category`), .NET replacement templates, and no further optional iteration after an empty one.
2. Constructs it does not support are rejected when the pattern is compiled, never matched differently: numbered
   group names, balancing groups, conditionals, class subtraction, `\G`, `\c`, named Unicode blocks.
3. A time limit (default one second) is checked every 4096 steps.
4. .NET is the oracle: `native-regex-parity-e2e.sh` diffs native against dotnet over a corpus and 1500 seeded random
   patterns.

## Consequences

- Native needs no regular expression library; wasm32 gets `Std.Regex` too.
- Performance is that of an interpreted backtracking matcher; there is no literal prefix or DFA optimisation.
- `Match.index` and `Match.length` count the units of the target's own `String` (UTF-8 bytes on native, UTF-16
  units on dotnet), so `input.substring(m.index, m.length)` is the matched text. Only native callers can read these
  fields today (#10620).
