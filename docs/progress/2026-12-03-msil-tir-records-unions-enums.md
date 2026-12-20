# MSIL lowers records, unions, enums and calls of other packages from TIR (docs/70 phase 4c, D962)

`Msil.TirLower` lowers non-generic records (construction, field reads, `.copy`, record patterns), non-generic unions with their case patterns, enums as ordinals and calls of functions of other packages from TIR behind `lyric build --target dotnet --via-tir` (D962). The class, constructor, field and callee tokens come from the registries the AST lowering filled, handed to the lowering as a linkage table; a type or callee the registries do not have, or have with other MSIL types, is a counted fallback. `scripts/ci/msil-via-tir/{records,unions,enums,xpkg}.l` run both ways in `msil-via-tir-e2e.sh`.

Records declared in other packages, the bundled standard library or a restored package are resolved through the same registries (D963), by one lookup closure shared with the functions of other packages.

`toString` of the scalars and `println` of `Double` and `Float` lower from TIR as the AST lowering renders them (D964: lowercase `true`/`false`, floating point in the invariant culture).

Reads of module-level `val`s (the inlined literals and the static fields) lower from TIR (D965).

The instance methods a non-generic record declares in its body, and calls of them, lower from TIR through their own seam (D966).

Calls of the functions of restored packages (registered under the bare FQN, with their declared parameter types in `restoredFuncParamTypes`) lower from TIR (D967); about 66 percent of the functions of the dotnet self-test sweep now lower from TIR.

Host `List[T]` values (`newList`, literals, `add`, `count`, indexing, `set`, `contains`, `removeAt`, `for`) lower from TIR as the `MListOp` instructions of the AST lowering (D968).

Assignment to the fields of a record, compound assignment on a field and `String.length` lower from TIR (D969).

The members of `impl` blocks (non-generic record target and interface) and calls through an interface lower from TIR (D970).

Unions declared in other packages (the standard library's error unions, the parser's kinds) lower from TIR (D971).

Generic unions (the standard library's `Option` and `Result` and in-bundle generic unions) and `?` lower from TIR (D972): closed instances, `MNewobjGenericCase`/`MNewobjGenericByName`, `isinst`/`castclass`/`ldfld` through the instantiation, and the Propagate pass; a `return` mid-operand is a counted fallback. The functions of the compiler and standard library closure lowered from TIR go from 12126 to 17914 of 29050.

Host `Map` values and `String.substring`/`contains` lower from TIR (D973); an or-pattern whose alternatives bind stays on the AST path.

More `String` members, enums of other packages, element assignment on lists and maps, and `mapGet`/`isSome`/`isNone`/`unwrapOr` lowered in place from TIR (D974).
