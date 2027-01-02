# D1696: a `.NET` library needs a format-22 package interface (#9272, #9555)

**Status:** accepted (owner decision on #9272, option A); implemented. Follows the D1571 precedent.

## Context

Two changes alter the ABI between separately built `.NET` assemblies. A `slice[T]` of a scalar or `String` is now always a
CLR array: a value from the host is converted where it enters a slice position, and the code that read such a position as
a `List<T>` is gone (#9272). An interface method with type parameters of its own is now a generic CLR method (#9555,
D1676). A library built earlier can pass a `List<T>` where an array is expected, or expose a slot with the old signature,
and fail at run time with nothing said at restore.

## Decision

1. The package interface format is 22. It encodes nothing that 21 did not; it marks the ABI.
2. A `.NET` library must carry format 22 or later (`requiredDotnetInterfaceFormat`). An older one is I0014: rebuild and
   republish it, then restore. Every old library is refused, not only those whose surface shows an affected type: a
   narrower rule would need a walk over every outward position, including dependency types and hidden exports, and a
   mistake in it is the run-time fault the rule exists to prevent.
3. The assemblies shipped with the compiler (the compiled standard library and the compiler bundles, found in the
   compiled standard library directory and its `selfhosted` directory) keep the minimum of 16: the bootstrap seed writes
   them in its own format.
4. JVM libraries are unaffected and keep the minimum of 16.

## Consequences

Every published `.NET` package, in this repository and in `lyric-ecosystem`, must be rebuilt and republished.
