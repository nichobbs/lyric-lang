# Ecosystem docs sync: docs/71 states the current state (docs/71 phase 3 prelude)

`docs/71-ecosystem-remediation-plan.md` had drifted from the tree it describes:
it placed the conformance suites in `lyric-testing` (they moved to
`lyric-conformance`, D604), read like work in flight for phases that had
shipped, and its audit table named libraries and gaps that were fixed or had
moved (the AWS libraries to `nichobbs/lyric-ecosystem`, D620; the Redis session
backend, D614). Every claim was checked against `main` before it was changed.

- **docs/71** is rewritten to the current state with a dated status line:
  phases 0 to 2 done, phase 3 in progress, phase 4 under way, what remains
  (section 4), and the open questions (Q-ECO-001 and Q-ECO-003 resolved,
  Q-ECO-002 open). History stays in the progress entries.
- **CLAUDE.md**: the docs/71 index entry, and the library entries for cache
  (not disk-backed), db, mq, jobs, mail, storage, search, testing (the mocks that
  exist) and conformance (the search suite runs only against the mock). A bullet
  records what moved to `lyric-ecosystem`, and the five libraries that had no
  entry (forms, ui, mcp, docker, generator-sdk) now have one.
- **Chapter 29**: lyric-proto is no longer described as dotnet only, the
  i18n "known gap" (#5439, closed) is gone, conformance suites are named as
  `lyric-conformance`, the matrix gains the `lyric-generator-sdk` row and the
  native notes for mq and jobs, and the D549 quotation says item 1 was
  superseded by D552.
- **docs/12 item 3, docs/01 section 0.1, the v1.0 release notes**: no longer
  say that `NOT_IMPLEMENTED` backends ship labelled; the release notes' backend
  table is the current state, with a 2026-12-02 re-check date.
- **docs/57**: a dated status block, with the search, mq and mock findings
  marked resolved and pointing at docs/71.
- **READMEs**: lyric-mq named `lyric-testing` as the home of its conformance
  suite and did not mention native. Every README `**Stability:**` line
  already agreed with its manifest (`scripts/ci/check-library-stability.sh`,
  27 libraries); `scripts/ci/check-decision-ids.sh` passes.

No code changed. The leftovers this sync lists in docs/71 section 4 (a Ws mock,
Db and i18n suites, the search suite against the in-tree backends, the JVM
coverage audit) are the next PR.
