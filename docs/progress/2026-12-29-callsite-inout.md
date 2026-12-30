# Caller-side checks for `inout` parameters

- #10393 (extends D1600): a cross-package call of a `pub` function with `requires:` and `inout` parameters is now
  checked at the caller, naming the caller's line. The JVM bridge registers every package's entry
  points before generating code, so an `inout` entry resolves.
