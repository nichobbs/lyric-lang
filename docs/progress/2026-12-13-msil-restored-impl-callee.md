# MSIL: a call of an impl member of a restored record lowers from the typed IR (docs/70 phase 4c part 19, D1385)

`externCaseMsil` reads the `$impl` member key and finds the callee among the record's registered methods (`externMemberMsil`), closing census finding #10014 (`lyric-mcp` tests, strict). Covered by `scripts/ci/msil-via-tir-restored` (`Echo`).
