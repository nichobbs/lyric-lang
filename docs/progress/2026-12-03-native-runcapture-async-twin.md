# Native: a coroutine calling `runCapture` lowers from TIR (D1041)

Docs/70 phase 4a (#8613). `Std.Process.runCaptureAsync` and `runCaptureWithInputAsync` are the async twins of the capture functions; the native TIR lowering redirects an in-coroutine call to them through the async-twin table, so the 8 functions the census showed for `a coroutine calling Std.Process.runCapture` no longer stay on the AST path. The dotnet and JVM kernels gain `hostRunCaptureListAsync` (forwarding to the synchronous capture).
