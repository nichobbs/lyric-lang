//! Web.Jobs - the interfaces the web server and its per-target kernel (`Web.Kernel.Runtime`) share: a background `Worker`, one accepted
//! request (`RequestJob`) and one step of an accept loop (`AcceptLoop`).
//!
//! They live in their own leaf package so the kernel does not import `Web` (which imports the kernel): a package import cycle is an
//! error (docs/20, B0020). `Web` re-exports them (`pub use Web.Jobs`), so `Web.Worker`, `Web.RequestJob` and `Web.AcceptLoop` are
//! unchanged for every caller.
package Web.Jobs

/// A background worker fired on an interval by `Web.serve`/`Web.start`
/// (issue #5359) — an interface, not a stored closure/function-value or a
/// name string meant for reflection-based lookup, for the same reason
/// `Handler`/`Middleware` are interfaces (see `Handler`'s doc comment,
/// issue #5363, and D099 for why reflection-based dispatch is rejected
/// outright). Register with `Web.addWorker`.
@stable(since = "0.3")
pub interface Worker {
  func tick(): Unit
}

/// One accepted request, run on its own thread-pool task by the dotnet accept
/// loops (#7997). An interface rather than a closure for the same reason
/// `Worker` is: a closure-typed value cannot be invoked from inside another
/// closure on this target, but an interface method can.
@stable(since = "0.3")
pub interface RequestJob {
  func run(): Unit
  /// Report that `run` failed with `message` (logged against the job's label).
  func fail(message: in String): Unit
  /// Best-effort recovery after a failure: answer the client with a 500. May
  /// itself fail when the connection is already broken.
  func recover(): Unit
}

/// One step of a server's accept loop: pull the next request from the listener
/// and hand it to a request job. `Web.Kernel.Runtime.runAcceptStep` runs it so
/// a failure of the listener itself (`nextContext` failing) is reported through
/// `fail` instead of silently ending the loop. Kept to `Web`'s own types so the
/// kernel's public surface needs no `Std.HttpServer` type.
@stable(since = "0.3")
pub interface AcceptLoop {
  func step(): Unit
  /// The listener can no longer make progress (`message` says why): surface it
  /// loudly and set a non-zero exit code rather than exiting 0 as if the
  /// server had shut down cleanly.
  func fail(message: in String): Unit
}
