# Extern aliases in the dependency-items census (docs/70 phase 5b, D1174)

The census treats every alias of one host type as one type (renaming to the smallest alias, over all loaded interfaces) and an extern item built from an interface takes its declared name. `@io`, like `@pure`, is not compared. Stdlib census: 103 of 108 packages; the remaining five are packages whose contract carries private generic copies (`__priv_*`, the §9.4 step) and `Std.Time`, now down to the `@io` lines the contract lost, which the census ignores.
