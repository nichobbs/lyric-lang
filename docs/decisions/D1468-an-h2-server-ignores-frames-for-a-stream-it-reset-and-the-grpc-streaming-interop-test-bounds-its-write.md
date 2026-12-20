# D1468: an h2 server ignores frames for a stream it reset, and the streaming interop test bounds its write (#10019)

**Status:** accepted; implemented.

## Context

`Grpc.StreamingInteropDotnetTests` ("a handler status chosen mid-stream") hung intermittently until the 600 s per-binary limit. Looping the binary under CPU load reproduced it (about one run in 100 to 250) and thread dumps showed the same state each time: the test thread in `Grpc.Net.Client`'s `WriteAsync` (a 60 kB message), the server idle in a socket read with no handler thread, and both sockets' queues empty. The server's trace showed it had answered with a trailers-only response and RST_STREAM(NO_ERROR) (RFC 9113 section 8.1) before the write. The client's own 30 s call deadline did not end the wait either, so the pending write is not woken by the call ending. The server's framing is the one Kestrel uses; sending the trailers and the reset in one socket write instead of two did not change the hang rate, so the pending write is a Grpc.Net.Client 2.65 behaviour, not a server defect.

Looking at the server for a cause found a real, separate defect. `H2Connection` answered DATA a client had already queued for a stream the server had reset with a second RST_STREAM(STREAM_CLOSED) and a stream error event. RFC 9113 section 5.1 says an endpoint that sent RST_STREAM must ignore the frames it receives on that closed stream. The client role already did; the server role did not (`isClientRole(state) and st.resetLocal`).

## Decision

- `H2Connection` discards DATA on a locally reset closed stream in either role, reclaiming the connection window and sending nothing (`http_h2conn.l`). DATA on a stream the peer reset, or that was refused, is still a stream error. `http_h2conn_tests.l` pins both.
- The interop test no longer waits unbounded on a third party's write. `clientWriteWithin` gives each write 5 s; a write that is still pending, or that fails, ends the loop, and the test reads the call's response status through `ResponseAsync` instead of completing the request stream. The assertion that matters (code `FAILED_PRECONDITION`, message "two is enough" reaches the client) is unchanged, and the loop asserts that the server's answer did stop the client.
- 700 runs of the binary under CPU load pass with no hang and no failure.
