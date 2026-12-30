# Caller-side checks for `out` parameters

- #10393: a cross-package call of a `pub` function with `requires:` and `out` parameters is now checked at
  the caller, naming the caller's line. A function whose `requires:` mentions an `out` parameter keeps only
  its own check.
