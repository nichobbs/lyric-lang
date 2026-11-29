# D904: the native TIR lowering takes bare `default()` placeholders, function values, `Option` of a function and qualified `impl` names

Status: accepted (docs/70 phase 4a, part 12; D520 slice 60).

## Decision

Four fallbacks the native fallback report (#9511's CI run, #8613) listed lower from TIR.

- **A bare `default()`** is the zero value of its type as the AST path lowers it (`zeroValueOf`): 0, false or 0.0 for a scalar, null for a reference, all zero bits for a by-value record or array. It is the placeholder a later `out` argument or assignment replaces (`var x: R = default()`; the 21 in `lyric-ws`'s `Ws.Kernel.Net`), which releases nothing, and `lyric_retain`/`lyric_release` ignore null. The lowering needs no marker to tell it from `T.default()` of a generic specialisation: `Tir.Mono` rewrites that to a construction (D887, D902), so a `default()` builtin node still at a record, union, list or `String` type is the placeholder.
- **A declared function used as a value** (`XGlobal` of a function symbol, such as `apply(twice, 21)` or a function stored in a field) is a closure of no captures whose body calls the function, the form `Lyric.Mono` gives the AST path (`{ p0 -> f(p0) }`). It is built by `lowerLambda` over a synthesised body, so the closure layout, destructor and call path are the lambda's own. A function with an `out` or `inout` parameter, and an `async` one, stay unsupported.
- **`Option[func(...)]` and the other instances of a generic union or record at a function type** register: `registerTirInstances` knew tuples, slices, lists and maps as instance arguments but not a closure type.
- **An `impl` method of a qualified interface** (`impl Web.Handler for ...`) is found: the AST name is `Target.Web.Handler.handle`, which has four dot-separated parts, so the three-part match missed it; the whole name is compared now, with the interface spelled as written or by its bare name.

One neighbour: `Std.Collections` generics such as `mapPutAll[String, String]` are ordinary functions the AST path instantiates on demand, so the instantiation hook no longer refuses the whole package; only `Std.CollectionsHost`, whose accessors the AST lowering replaces by name, stays excluded.

Covered by `scripts/ci/native-via-tir/placeholders.l` in `native-via-tir-e2e.sh` (every function from TIR, the same output as the AST path, a clean AddressSanitizer run), and `examples/native-web`, which now lowers entirely from TIR (8 of 8 functions, 266 of 266 in the bundled standard library).
