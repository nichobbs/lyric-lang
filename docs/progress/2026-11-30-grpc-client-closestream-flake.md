# The gRPC client's closeStream flake was dotnet thread-pool starvation (#9514)

`client_h2_tests` "closeStream cancels the call and wakes a blocked reader" read `end` where it expected `Cancelled`, failing every run on a four-core machine. Tracing `nextMessage` showed the reader task had not started when `closeStream` ran: `startTask` is `Task.Run` on dotnet, and the test server's accept loop and connection task, the `H2Client` reader and the channel janitor each parked one of the pool's four threads, so the reader waited on the pool's thread injection (twelve parked tasks took 7.5 s to start). See D954.

- `h2Connect` and `Grpc.openChannel` call `ensureThreadCapacity(1)` (floor 200 workers) before they start a parking task.
- `ensureThreadCapacity` only ever raises the pool minimum and is guarded, so a client cannot lower a server's sizing.
- New `http_server_host_tests.l` case pins that 150 parked tasks all start promptly.

The test file is untouched. Verification: the test passed 50 consecutive runs on dotnet and on the JVM, and `client_h2_tests.l` and `http_h2client_tests.l` pass in full.
