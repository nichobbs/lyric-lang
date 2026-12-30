# Caller-side checks for `async` functions

- #10393: a cross-package call of a `pub async` function with `requires:` is now checked at the caller, naming
  the caller's line. A `spawn` of one, and an async generator, keep only the callee's check.
