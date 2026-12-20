# 2026-12-18: backend packages declare a bounded interface version range (D1514)

Q-ECO-002 of docs/71 is resolved. `[package] backend_of = [...]` names the
interface packages a backend implements (`F0058` for a malformed value);
`lyric publish` refuses a backend whose dependency on each interface is missing
or is not a bounded interval such as `[1.2.0,2.0.0)` (`F0059`), before any DLL
lookup or network access. `Mf.isBoundedVersionRange` is the predicate.

Tests: `manifest_self_test.l` (parsing, `F0058`, the range predicate) and
`scripts/ci/publish-stability-e2e.sh` (seven publish cases). Docs: D1514,
language reference (publish manifest fields), book chapter 29 and appendix B,
docs/71 sections 4 and 5.

Remaining in `lyric-ecosystem`: add `backend_of` and a range to each backend
manifest (that repository's change, not this one).
