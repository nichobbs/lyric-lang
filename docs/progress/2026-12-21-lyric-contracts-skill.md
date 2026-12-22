# 2026-12-21: the lyric-contracts Agent Skill

Issue #10250. `skills/lyric-contracts/SKILL.md` packages the contract chapters (book 8, 17, 18, 19) and docs/15 for a coding assistant: level choice, clauses in the decidable fragment, the prove loop (`--json`, `--explain`, V0005 to V0008, V0026, V0027, V0033), and what not to do (weaken a contract, add `@axiom` or `assume`, use `--allow-unverified`, ignore `assumptions`). Two worked tasks live in `skills/lyric-contracts/examples/` (a precondition fix and a loop invariant), each as a `before/` and `after/` package.

`scripts/ci/lyric-contracts-skill-check.sh` runs in the proof-only-examples CI step: it checks the frontmatter, that every V-code and `lyric prove` flag the skill cites exists in the compiler's sources, that every linked path exists, and that the worked tasks behave as the text says against the real binary. It is linked from the README, book chapter 1 (toolchain table) and book section 18.10.

The skill lives in a top-level `skills/` directory, not `.claude/skills/`, because it is for users of the language and must be copyable.
