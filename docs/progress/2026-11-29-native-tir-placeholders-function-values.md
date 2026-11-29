# The native TIR lowering takes placeholders, function values and `Option` of a function (docs/70 phase 4a, D904)

## What shipped

- A bare `default()` lowers as the AST path's zero value (null for a reference), a declared function used as a value lowers as a closure of no captures, and `Option[func(...)]` and the other generic instances at a function type register.
- The impl member of a qualified interface (`impl Web.Handler for ...`) is matched by its whole name, so the three `examples/native-web` functions that had "no TIR body" lower from TIR.
- `mapPutAll[String, String]` and the other `Std.Collections` generics instantiate through the AST path's names; `examples/native-web` lowers 8 of 8 functions and 266 of 266 bundled standard-library functions from TIR.
- `scripts/ci/native-via-tir/placeholders.l` and its e2e section pin the output against the AST path's and run under AddressSanitizer.
