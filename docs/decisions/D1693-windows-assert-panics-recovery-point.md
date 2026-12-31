# D1693: `assertPanics` on Windows catches the panic in the test process

**Status:** accepted. Closes #9157 for Windows; wasm32-wasi stays unsupported. Supersedes, for
Windows only, the "No Windows twin yet" limit of D608 and its rejection of `longjmp` there.

## Context

D608 runs the body of `assertPanics` in a forked child, and rejected `longjmp` out of the body:
it leaked references, skipped `defer` blocks, could leave mutexes held and had nowhere to jump
from a coroutine or another thread. Windows has no `fork`, so every native test using
`assertPanics` failed there. D1509 and D1584 have since given native `catch Bug`: a recovery point
that releases the Lyric locks taken inside it and aborts, without jumping, on a panic in a
scheduler task, a C callback or the runtime. A `CreateProcess` twin would need the test binary to
run one `assertPanics` call by name, which a closure does not have.

## Decision

`lyric_panic_trap_enter` returns -4 on Windows, and `Std.PanicTrapHost` then runs the body inside
`try`/`catch Bug`. What D608 objected to and D1509 does not remove is accepted for a test binary
on this target: the abandoned frames leak their references (there is no leak checker on Windows)
and run no `defer`. Linux and macOS keep the forked child, which has neither cost.

## Differences from the forked child

The body's effects on memory stay visible. A body that exits or crashes ends the test binary
instead of failing the one assertion. A panic the recovery point cannot take ends it too.

## wasm32-wasi

There is no process to spawn and no `setjmp`, so `assertPanics` still fails there with a message
saying so.
