# JVM: the constructor and selective-import scope maps are deleted (#8895, first slice)

- The `~ctor-*` and `~selimport~` maps and the header bookkeeping that only
  they fed (about 1,000 lines) are gone from `jvm/` (D1611). Method headers
  and the reachability graph still use the import overlay, which the next
  slice replaces.
