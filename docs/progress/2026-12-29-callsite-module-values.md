# Caller-side checks in module values and wire bindings

- #10393: a cross-package call in a module `val` initialiser or a `wire` binding is now checked at
  the caller, naming the caller's line.
