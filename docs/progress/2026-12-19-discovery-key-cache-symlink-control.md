# Discovery caches path keys per search; positive symlink control (D1503 follow-up)

`containingEntries` and `packageFileSetForSource` resolve each path's
`pathKey` (a `realPath` call) once per search instead of once per entry per
manifest. `scripts/ci/prove-package-scope.sh` gained a positive control: links
to a file and a directory of a package with no shadowing sibling are proved,
so a link does not turn a provable file into a rejected one.

Also recorded on #2280: the zero-parameter lambda spelling (`{ 5 }` against
`{ -> 5 }`) is already decided by D1004; the formatter writes `{ -> e }` and
the loss guard accepts the arrow it adds.
