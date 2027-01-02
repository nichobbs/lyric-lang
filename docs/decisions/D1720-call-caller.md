# D1720 - `call.caller` (#8715)

**Status:** shipped.

## Context

docs/26 §4.3 listed `call.caller: Option[SourceLoc]`, but the weaver had no way
to see a call site, so any reference was A0043.  Weaving runs per package before
the type check, and a caller can be in another package or a restored library.

## Decision

- `Std.SourceLoc` holds `SourceLoc { file, line, column }` and
  `callerLocation`.  `file` is the file's name without its directory, so a build
  does not depend on where it ran.
- When an aspect of a function reads `call.caller`, every wrapper of its chain
  takes the position as three leading parameters, the outermost wrapper is the
  private `__lyric_at_<f>`, and `<f>` forwards to it with no position.
- The typed-IR pass that adds caller-side precondition checks (`Lyric.Tir.Callsite`,
  docs/70 §10.2) redirects every direct call of `<f>` to `__lyric_at_<f>` with
  the position of the call, after its own rewrite.  A compiled library records
  the entry as a hidden export.

So `call.caller` is `None` for a call that reaches the function other than by a
direct call: through a function value or an interface, from host code, and an
entry point.  It is also `None` for a generic function of a compiled library,
whose instances carry the forwarder's body, and for a dot-named function of one.  #10715 tracks those two.

Passing the position rather than an `Option` keeps the caller side free of any
type it would have to load.
