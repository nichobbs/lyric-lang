# D1514 — An ecosystem backend declares a bounded version range on its interface package (Q-ECO-002)

**Status:** accepted

Resolves Q-ECO-002 of docs/71. Builds on D552 (interface package, in-tree
reference backend and conformance suite in `lyric-lang`; SDK-bound backends in
`nichobbs/lyric-ecosystem`) and D561.

Context: a backend package (`Lyric.Cache.Redis`, `Lyric.Mq.Sqs`, ...) compiles
against an interface package (`Lyric.Cache`, `Lyric.Mq`, ...) that ships from
another repository on its own cadence. Until now nothing said which interface
versions a backend supports, and a bare dependency version such as `"1.2.0"`
means "1.2.0 or later" to NuGet, so a breaking interface release would be picked
up by an old backend at restore time.

Decision:

1. A backend declares the interface packages it implements with
   `[package] backend_of = ["Lyric.Cache"]` (an array of distinct, non-empty
   package names; a malformed value is a manifest error, `F0058`).
2. `lyric publish` refuses a package whose `backend_of` names an interface that
   is not in `[dependencies]` as a registry dependency, or whose version for it
   is not a bounded interval: lower bound inclusive or exclusive, upper bound
   exclusive, for example `"[1.2.0,2.0.0)"`. A bare version, `*`, an exact pin
   `[1.2.0]`, an open upper bound `[1.2.0,)`, or an inclusive upper bound is
   refused with `F0059`, before any DLL lookup or network access. A package with
   no `backend_of` is unaffected.
3. The range is the compatibility statement: an interface release inside it is
   one the backend has been tested against, and the interface package follows
   SemVer, so the upper bound is the next incompatible release (the next major,
   or the next minor while the interface is `0.x`).
4. The second half of the working arrangement, the version of
   `Lyric.Conformance` a backend's CI runs, stays a CI convention in
   `lyric-ecosystem`: it is a test-time dependency, and `[dependencies]` ships to
   consumers, so `publish` cannot check it. A backend's CI must run the suite
   for every interface release its range admits at the range's two ends.

Not decided here: a dev-dependency table (which would let `publish` check the
conformance pin too), and the registry flow of docs/39 (docs/71 section 4 item 2).
