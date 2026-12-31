# A read racing `closeStream` is Cancelled, not a clean end (#10553)

`Grpc.Client.nextMessage` and `receiveMessage` answered `Ok(None)` for a handle that `closeStream`/`closeCall` had
dropped, so a reader that started late saw a cancelled call as a finished one (the JVM flake of
`client_h2_tests.l`). A read of a handle closed before its call ended is now `Err(Cancelled)`; a call that ended on its own still reads
`Ok(None)` after it is closed.
The two `lyric-grpc/interop` assertions that pinned a clean end after an early close now expect `Cancelled` (D1681).
