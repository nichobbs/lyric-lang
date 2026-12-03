# D951 - A bare nullary-case arm takes the result's type arguments from its sibling arms, not the scrutinee's

**Status:** shipped (#9621)

## Decision

On `--target dotnet`, `match opt { case None -> None; case Some(n) -> Some(value = show(n)) }` over an `Option[Int]` whose result is an `Option[String]` built `Option_None<Int>` for the first arm, and the consumer's cast to `Option[String]` threw `InvalidCastException`. The match lowering (`lowerMatchExprMsil`) has no checker types: it types a bare `None` from a running canonical of the type arguments of the concrete arms lowered so far. When no arm had been lowered yet (a `None` first) and no construction hint was in scope (a lambda body, which has no declared return type), #3943 seeded the canonical from the scrutinee's own `Option` arguments, a guess that is right only for an identity-preserving rewrite.

1. The seed stays as the fallback for a match with no concrete arm at all.
2. A bare nullary arm lowered while no concrete arm had fixed the canonical is recorded with the offset of its body in the arm's buffer. After every arm is lowered, if a concrete `Option` arm fixed the canonical, each recorded arm's body is cut off and lowered again with that canonical. A bare nullary-case path reads no local and has no side effect, so lowering it after its arm's scope has closed is equivalent to lowering it in place (the same argument as the tuple holes of #7455).
3. `lyric-compiler/lyric/match_nullary_case_instantiation_self_test.l` pins the shapes on dotnet and the JVM (`None` first and last, expression- and block-bodied functions, `val` with a type, returned match, lambda body, nested matches, `Err` arms across `Result` instantiations, a user generic union), and is the test docs/70 phase 4c's TIR port of this lowering must also pass. The JVM and native backends were already correct.

## Consequences

The `noHostMember()` workaround in `lyric-compiler/jvm/codegen/06_items.l` stays: the compiler is built in stage 1 by the last released compiler, which does not have this fix, so it can only go once a release carrying D951 is the stage-0 seed.
