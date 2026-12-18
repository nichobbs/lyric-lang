# lyric-grpc: TLS option tests and the deadline-relabel heuristic documented (#9404)

- `client_h2_tests.l` now covers `TlsTrustInsecure` and an mTLS client identity
  through `Grpc.openChannelWith` against the in-process TLS peer (a server that
  requires a client certificate refuses a channel without one with
  `Unavailable`), on dotnet and the JVM.
- The deadline relabel (a server CANCEL within 100 ms of the call's deadline
  reads as `DeadlineExceeded`) already applied only to calls that carry a
  deadline, and so sent `grpc-timeout`; it is now documented on `callUnary` and
  in the README, with the source comment saying so.
- The two JVM workaround comments in `client.l` and `server.l` link #9399 and
  #9398 (both fixed in the compiler) so the helpers can go once the fixes are
  in a released toolchain.

Still open under #9404: TLS against grpc-java (the interop project) and the
native target.
