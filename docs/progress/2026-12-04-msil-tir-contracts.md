# MSIL lowers `requires:` and `ensures:` through `Tir.Contracts` (D977)

Docs/70 phase 4c, part 4, slice 3. `lyric build --target dotnet --via-tir` runs `Lyric.Tir.Contracts` over the bundle (after `?`, before `Tir.Mono`), under the build's contracts policy, and lowers a function whose clauses have become asserts in its body instead of sending it back to the AST path; a violated precondition panics with the AST path's message. Protected-entry barriers stay on the AST path. `scripts/ci/msil-via-tir/contracts.l` runs both ways in `msil-via-tir-e2e.sh`. See D977 and docs/70 section 13, phase 4c.
