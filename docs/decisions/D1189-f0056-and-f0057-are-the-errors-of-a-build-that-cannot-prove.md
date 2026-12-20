# D1189: `F0056` (no SMT solver) and `F0057` (`--prove` on a single-file build) (docs/70 §10.3)

Status: accepted (docs/70 phase 6b part 2, slice 1). Extends D1187.

- `F0056`: `--prove` or `[build] prove = true` needs an SMT solver (`Lyric.Verifier.findZ3`, `findCvc5`: `LYRIC_Z3`/`LYRIC_CVC5` or `PATH`) and none was found. The build stops before it compiles anything; it never silently records no proofs, since a library meant to give proofs would otherwise ship without them.
- `F0057`: `--prove` was given to a build of a single source file. A single-file build has no manifest, no dependencies to hold the interface of, and its interface is not meant to be consumed; recording proofs for it is not implemented. A project build (a `lyric.toml`) is.
- Both are errors, not warnings: the artifact would not be the one the author asked for. Neither code is issued by any other check; both were free on main and in open PRs when claimed.
