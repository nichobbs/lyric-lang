# D1394: the async instance with an `out` parameter fallback is unreachable, and a refused async instance is pinned by a fixture (docs/70 phase 4c part 21)

**Status:** accepted; implemented. Corrects D1391, which counted "an async function with an out or inout parameter" as a fallback of a synthesised async instance.

## Decision

An `async` function cannot have an `out` or `inout` parameter (T0183, docs/01 §5.2 and §7.1: the parameter would have to stay a live reference to the caller's place across every `await`), so an instance of one cannot exist and the check D1391 added to the instance header (`asyncInstHeaderProblemMsil`) is unreachable. It is deleted; the header problem of an async instance is `TirLower.tirInstanceHeaderProblem`'s, as for a plain instance.

The census fallback path of an async instance (the state machine the typed IR refuses) is pinned by `scripts/ci/msil-via-tir/async_instance_refused`: an async generic with a local of a function type that returns a task is refused (`a local of type func(): Int`), and the strict build reports it as I0004 naming the instance and the reason, with its callers' `await` as the second error, instead of emitting a call of a function that does not exist. The refusal is a gap of its own, tracked in #10031 (the non-strict build fails on the AST path as well); the fixture fails when the shape starts lowering, to be replaced then by one that is still refused.

## The census

The MSIL fallback census on main after #10028 (19402 of 19810 functions from TIR) has two reasons, both the AST monomorphiser's specialisation copies (371 `no TIR body`, 37 `an extern stub: no TIR body`) and no refusal by the lowering; posted on #8613.
