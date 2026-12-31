# D1584: native `try` / `catch Bug`

**Status:** accepted. Refines D-N-003 (native panics abort) and extends D1509.

## Context

`--target native` refused `try`/`catch` (`N0007`), so `lyric-mcp`, `lyric-health` and `lyric-search`, which isolate
handler panics with `catch Bug`, did not build natively (#10559). D1509 already recovers a panic for
`runGuarded` with `setjmp`.

## Decision

1. A `try` with a `catch` is lowered to a recovery record on the guard stack of D1509 (`lyric_try_enter`) and a
   `_setjmp` in the function's own frame. Every normal way out of the block (fall-off, `return`, `break`,
   `continue`, `?`) pops the record; a recovered panic pops it before the handler runs.
2. `catch Bug` and `catch Exception` both handle every panic; other types are `N0041`. The binding holds the
   panic message. A `finally` also gets a recovery record around the block and the handler: a panic leaving the
   statement runs `finally` and is raised again (`lyric_try_take`/`lyric_try_rethrow`).
3. A function containing a recovery point is `noinline optnone`, so a local the block assigned is read from memory
   by the handler.
4. What a recovery skips and releases is D1509's: no `defer` on abandoned frames, leaked references, locks
   released. Panics in scheduler tasks, C callbacks and the runtime are not caught. `await` inside `try` in an
   async function is already `V0012` on every target, but a plain call can still suspend the task there (a direct
   async call, a sleep or a socket read). A jump buffer does not outlive the resumption that saved it, so every
   suspend point inside a `try` pops the records of the enclosing blocks and arms them again on resume. A panic in
   an awaited task the scheduler resumed stays uncaught, as in D1509.
5. `Std.Task.runWithin` catches a panic on its worker thread and raises it again on the waiting caller, as the
   managed targets propagate a task's exception, so `lyric-health`'s per-check isolation holds natively.
6. wasm32 has no `setjmp` here: the block runs directly and a panic ends the program.

## Consequences

- Native code that catches panics on a hot path pays for the unoptimised function; the three libraries catch at
  handler boundaries.
- Recovery leaks per panic, bounded by the abandoned frames, as for `runGuarded`.
