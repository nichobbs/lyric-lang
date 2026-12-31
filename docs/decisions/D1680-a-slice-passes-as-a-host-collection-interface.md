# D1680: a slice is accepted where a host collection interface is expected (#10542)

Status: accepted. Ruling by the owner, refined by the coordinator for the cases the ruling did not cover.

## Decision

A `slice[T]` passes, without an explicit conversion, where the host wants `IEnumerable<T>`, `IReadOnlyCollection<T>`,
`IReadOnlyList<T>`, `ICollection<T>`, `IList<T>` or their non-generic forms (.NET), or `java.lang.Iterable`,
`java.util.Collection` or `java.util.List` (JVM). No host can write through to the slice. Native has no such
interfaces.

- .NET, scalar or `String` elements: the slice is a `T[]`, which implements the interfaces. No conversion.
- .NET, host class elements: the slice is a `List<object>` at run time (#2539). It passes as it is where
  `List<object>` implements the interface; for a generic interface at the class it is copied into a new `T[]`. That
  copy is the defined conversion for this case, not a stopgap: #2539 makes it free.
- JVM: a read-only view with no copy: `Collections.unmodifiableList(Arrays.asList(array))` for an `Object[]` slice,
  and the generated `Lyric$PrimListView` (an `AbstractList` over `java.lang.reflect.Array`, boxing per read) for a
  primitive array.

The element types must be compatible; on .NET a value-type element does not widen to `object`.

## Alternatives rejected

- A read-only typed view on .NET for class slices: a Lyric record cannot implement an open generic
  `IReadOnlyList<T>`.
- Rejecting class slices on .NET or primitive slices on the JVM with a diagnostic.

## Consequences

`Lyric.Tir.Build.hostUpcastKind` writes a `CvBoxToHost` node for the conversion; `Msil.TirLower` and `Jvm.TirLower`
lower it. The checker accepts the same pairs in assignments and arguments.
