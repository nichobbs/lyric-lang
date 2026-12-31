# Caller-side checks for generic records' methods (#10393)

A cross-package call of a method of a generic `pub` record is now checked at the caller, like a method of a
non-generic one. The interface's hidden-member filter names only the two entry prefixes. `impl` methods keep
the callee's check.
