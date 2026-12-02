# 2026-12-02 - MSIL: a bare `None` arm no longer takes the scrutinee's type arguments (#9621, D951)

`lowerMatchExprMsil` seeded a `None` arm reached before any concrete arm from the scrutinee's own `Option` type arguments, so `match o { case None -> None; case Some(n) -> Some(value = show(n)) }` over an `Option[Int]` built an `Option_None<Int>` where the result is `Option[String]`, and the caller failed with an InvalidCastException. It showed where no construction hint is in scope, such as a lambda body. The arm is now lowered again with the type arguments of the concrete sibling arms once they are known; see D951.

New `lyric-compiler/lyric/match_nullary_case_instantiation_self_test.l` (12 cases) runs on dotnet and the JVM in CI and through `make test-emitter`. The `noHostMember()` workaround in `lyric-compiler/jvm/codegen/06_items.l` stays until a release with the fix is the stage-0 seed (#9630).
