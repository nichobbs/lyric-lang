# The h2 client's protocol-violation test starts its call before the peer misbehaves (#9434)

"a peer that violates the protocol fails the connection with a protocol error" failed intermittently on dotnet ("h2StartCall was refused") and in the JVM job. The peer wrote its out-of-order PING at accept time, so the client's reader could fail the connection before the test's own `h2StartCall`, which a failed connection correctly refuses. The "worker fails on purpose" line in the issue is expected stderr from `http_server_host_tests.l`, not from this test.

The peer script now waits for the request HEADERS (`peerNext(pc, isReqHeaders, 5000)`) and then sends the PING, so the call is in flight when the violation arrives. The client is unchanged and the test's assertions and bounds are untouched.

## Verification

Installed toolchain, test run alone. Before: 15 of 30 dotnet runs failed. After: 50 of 50 on dotnet; on the JVM 40 consecutive passes. One JVM run in an earlier batch of 8 failed while other loops were saturating the machine; its output was not captured and the cause is unknown, so it is not claimed fixed.
