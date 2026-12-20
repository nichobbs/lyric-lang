# H2Conn: a budget on queued PING and SETTINGS ACKs (#9397)

`H2Conn` queued one PING ACK per inbound PING and one SETTINGS ACK per inbound
SETTINGS frame with no limit, so a driver whose writes stalled accumulated
output for as long as the peer kept flooding (CVE-2019-9512 and CVE-2019-9515).
`H2ShutdownState.pendingAcks` now counts the ACKs queued since the driver last
wrote; past `maxPendingAcks()` (1000) the connection fails with
`ENHANCE_YOUR_CALM`. Drivers call the new `outboundDrained(conn)` after each
successful write of `feed`'s output: `Std.HttpServer`, `Std.HttpEngine.H2Client`
and `Grpc.Server` do.

`http_h2fuzz_tests.l` replaces the "floods are legal" case with one that drains
between rounds (still legal) and one that floods PING or SETTINGS undrained in
both roles (cut off, outbound bounded by the budget). Run on dotnet and the JVM.
