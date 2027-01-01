# D1711 - `T?` is its own host-nullable type, read as `Option[T]` where one is expected (#10617, #10613, #10616)

**Status:** shipped. The owner chose this on #10617. Extends D1694, whose T0276 rule stands with `.toOption()` added. Supersedes the statement in `docs/01` §4.5 and book
chapter 4 that `T?` lowers to `Option` and that `?` works on it.

## Context

`T?` is the type of a host result that may be null (D435). Only `??` built; a case pattern, `?`, a member,
`==`, `println`, concatenation and interpolation passed the checker and failed to build (I0001, I0002,
I0004). The specification said both that `T?` lowers to `Option` and that Lyric has no nullable type (D107).

## Decision

- `T?` stays a distinct type. No Lyric value converts to it.
- Where an `Option[T]` is expected, a `T?` is converted as D107 converts a host return: null is `None`,
  anything else `Some`. The checker accepts it; the typed IR builder inserts `CvNullableToOption` on every
  target.
- `x.toOption()` is the same conversion written out.
- `??` is unchanged.
- The derived printing of a value holding a `T?` (a record field, a slice element) renders it through the same
  conversion, `Some(v)` or `None` (#10619): the renderer is the compiler's, so it is not a use of a bare `T?`.
- Any other use is **T0276**, naming `.toOption()` and `??`.

On `--target native` a `T?` of a reference type is that reference, `null` being absent; `??` and the
conversion are a null test. The `object` form is the language's own (method headers, locals, fields of function bodies). A host member's
signature names the inner type (`string` for a `String?` parameter or result), and the value is cast where it
crosses. A `T?` of a reference type is also accepted as an argument of a host call resolved from metadata.
`scripts/ci/nullable-ilverify.sh` runs BCL members with `T?` arguments and results under ilverify.

On `--target dotnet` every `T?` is held as `object` (the reference, or the scalar boxed), as the method
headers already declared it, and cast or unboxed where it is read. A nullable scalar has no native form yet: a native build that meets one fails with N0007 naming
nichobbs/lyric-lang#10629.
