# lyric-ws answers a client Ping with a Pong (#9364)

`Ws.Kernel.Net`'s read loop now queues a Pong carrying the Ping's application
data (RFC 6455 5.5.2) through the outbound queue as a control frame, which is
exempt from the `maxOutboundBytes` bound, and still delivers the Ping to
`onMessage`. A handler that used to reply to `Ping` itself now sends a second
Pong; replying is no longer needed.

`tests/ws_e2e_tests.l` checks the Pong's payload and that exactly one Pong is
sent, on dotnet and the JVM (the suite also runs on native). The README no
longer lists the missing auto-pong as an Autobahn blocker.
