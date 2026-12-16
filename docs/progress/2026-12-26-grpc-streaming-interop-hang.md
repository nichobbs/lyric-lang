# gRPC streaming interop hang (D1468, #10019)

Reproduced `Grpc.StreamingInteropDotnetTests` hanging by looping the binary under CPU load, and took thread dumps with `dotnet-stack`: the test thread was stuck in `Grpc.Net.Client`'s `WriteAsync` after the server had ended the call with a trailers-only response and RST_STREAM(NO_ERROR); the server was idle. Fixed an adjacent `H2Connection` defect found on the way (a server answered DATA queued for a stream it had reset with a second RST_STREAM, against RFC 9113 section 5.1) and bounded the test's write wait; 700 looped runs pass.
