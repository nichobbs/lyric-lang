# Verifier: functions with no written result type; caller-check cleanups

- #10383: a sibling-file function with no written result type is applied by its contract, as `Unit`
  (D1629). Tests for `inout` and sibling-file `Unit` callees.
- #10393: the review suggestions of #10411 (a dead loop, two comments, a test that a user name merely
  containing `__lyric_pre_` keeps its own name).
