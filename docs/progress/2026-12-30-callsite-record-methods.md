# Caller-side checks for record methods

- #10393: a cross-package call of a method of a `pub` record with `requires:` is now checked at the caller,
  naming the caller's line. The generated entry points are not part of the package interface.
