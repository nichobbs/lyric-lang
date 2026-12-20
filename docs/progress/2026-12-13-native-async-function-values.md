# Native: an async function bound to a local is awaited through it (D1409, #10035)

`val g = fetchOne; await g()` builds on `--target native`: an async function value is a closure that returns the task, a reference to an async function is a forwarding closure over `spawn f(...)`, and a call through the value awaits the task at the call. Covered by a new ASan case in `llvm_self_test_async.l`. The JVM counterpart is #10034.
