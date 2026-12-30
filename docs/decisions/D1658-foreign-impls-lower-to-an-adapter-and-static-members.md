# D1658: a foreign `impl` is an adapter record plus static members on dotnet and the JVM (#10456)

**Status:** shipped (generic targets on dotnet: #10477). Implements D1657.

## Decision

- Before the type check, on the managed targets, `Lyric.ImplAdapters` appends for
  each `impl I for T` (`I` local, `T` not declared by the package) a `pub record
  __LyricAdapter_I_T { pub __target: T }` and an `impl I for` it whose methods
  call `self.__target`'s.  `Self` parameters are unwrapped and a `Self` result
  wrapped.  The adapter is ordinary Lyric, so the checker, the package
  interface, reference restoring and record equality need nothing new: `==` on
  two interface values compares the wrapped values.
- The IR builder wraps a `T` converted to `I` in the adapter, turns `case x is T`
  on an `I` value into a test of the adapter that binds the wrapped value, and
  keeps a direct call on a `T` value as a call of the `impl` member itself.
- The backends emit the members of such an `impl` as static methods (MSIL in the
  package's `__TirInstances` class, the JVM in a class named after `T` in the
  package) and give `T` no interface.
- A method name the target already uses is T0267.

## Alternatives rejected

- Each backend synthesizing the adapter class itself: two implementations of the
  forwarders, `Self` handling and equality, and new cross-assembly registration.
- Dispatching a direct call through the adapter: it allocates, against D1657.
