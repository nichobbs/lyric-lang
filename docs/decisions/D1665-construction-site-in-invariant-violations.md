# D1665: an invariant violated at construction names the construction site

Date: 2026-12-30
Refs: #10393, #8616 (docs/70 10.2)

Each type with invariants gets, beside `__lyric_checked_<Type>(value)`, a second checker
`__lyric_sitechecked_<Type>(value, site)` that makes the same checks and ends each message with
`(constructed at <site>)`. The caller-site rewrite calls it at constructions between the packages of one build.

The first checker is unchanged, so public-boundary checks, restored libraries and packages built by an earlier
compiler are unaffected and the package interface format does not change. A second function was chosen over a
new parameter on the existing checker for that reason.
