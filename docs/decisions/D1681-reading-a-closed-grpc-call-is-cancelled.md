# D1681: a read of a gRPC call the caller closed before its end is `Cancelled` (#10553)

Status: accepted (coordinator ruling).

`Grpc.Client.nextMessage` and `receiveMessage` answered `Ok(None)`, a clean end, after `closeStream`/`closeCall`,
including for a reader that had not started reading when the close ran. A clean end claims that every message arrived,
which is false for a call the caller cancelled.

A read of a handle closed before its call ended is `Err(Cancelled)`, as grpc-java and `Grpc.Net.Client` report. A call
that ended on its own still reads `Ok(None)` after it is closed.

This changes behaviour that `lyric-grpc/interop` pinned ("a closed stream reads as end of stream"); those two
assertions now expect `Cancelled`.

Rejected: keeping the clean end and only making the flaky test wait for its reader, which leaves a cancelled call
reading as a completed one.
