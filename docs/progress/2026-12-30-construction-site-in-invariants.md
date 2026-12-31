# Invariant violations at construction name the site (#10393)

A construction that breaks an `invariant:` now reports `(constructed at <package>/<file>:<line>:<column>)`,
between the packages of one build (D1665).
