# D1442 - MSIL lowers a set of scalar, collection, delegate and pattern shapes the strict census found from the typed IR (docs/70 phase 4c part 25)

**Status:** accepted; implemented (found by the strict-mode census of D1403).

## Decision

- **`print(x)` of a scalar that is not a `String`** (`print(42)`, `print(true)`, `print(1.5)`) writes the `toString` of the value, as `println` renders it, with `Console.Write(string)`.
- **`a xor b` on two `Bool`s** is `xor` of their 0 and 1 (`IoBitXor` on `Bool`); `and` and `or` are the short-circuit forms the builder already lowers.
- **`"s " + x` where `x` is a distinct type or a range subtype of a scalar** (`type Age = Int range 0 ..= 150`) concatenates the `toString` of the scalar underneath, as it does for the scalar itself.
- **`default()` at a type parameter of the enclosing generic class** (`Std.Collections.mapGet` instantiated inside a member of a generic type) is a scratch local of `!n` zeroed by the new `MInitobjTypeVar` (`ldloca; initobj !n; ldloc`), which is correct whatever `T` is instantiated with. The assembler builds the VAR TypeSpec as it does for `MBoxTypeVar`.
- **A parameter of an async generator that the AST lowering registers as `object`** (a `List` of tuples, a closed generic class): the generator's parameters are the first locals of its `MoveNext`, read from the class's own fields by the code generator, so the typed lowering keeps the `object` local and reads a narrowed copy it makes after the parameters. Async functions that are not generators narrow when the parameter is read from its field (D1439).

- **`==` on `List`s of `Double` or `Float`, and on `List`s of lists.** `Double.Equals` and `Single.Equals` are D172's relation (`NaN` equals itself, `0.0` equals `-0.0`), so a list of them compares by the boxed `Object.Equals` like a list of integers; a list of equalable lists compares each pair of elements as lists, recursively.
- **A lambda for a host parameter typed `Func<object, ..., object>` or `Action<object, ...>`** (a generic host member erased by the AST lowering) is the ordinary erased lambda, not the typed delegate, and the two spellings of that closed generic (`MGenericInst` and `MGenericInstByName`) are one type at an argument.
- **`==` and `!=` on tuples, sets and maps** (and on a `List` whose elements are not scalars) are the AST lowering's structural-equality instructions (`emitStructuralCollEqMsil`, D172), asked of the code generator through `TirLowerEnv.structuralEq` with the number of locals and labels the function has so far, so they number their own after them and the lowering splices them in. `==` on a class the checker left as an operator (a record with a `var` field that does not derive `Equals`, an opaque or protected type) compares identity; the structural records were rewritten to calls of their `equals` earlier (D164).
- **`println` and `print` of a host value** (`TimeSpan`) write its `toString`; the zero value of a host struct is a zeroed scratch local.
- **`for (a, b) in <generator or host collection>`** destructures each element with an irrefutable pattern.
- **A slice of tuples** is the same `List`-backed form as a slice of any class (`slice[(Option[Int], Int)]`).
- **`case p is T`** on a scrutinee whose type is `T` already tests the inner pattern against the scrutinee.
- **An `@externTarget` stub whose TIR and AST types differ only where one has a host reference type and the other `object`** (the AST lowering's erasure of a closed generic host class) is emitted from the AST's types, which every caller uses, and counts as lowered.
- The message of "a value for a generic case field whose type is not the field's" names both types.

## Verification

`scripts/ci/msil-via-tir/scalar_forms.l` (2 of 2 from TIR) and `structural_eq.l` (6 of 6 from TIR). Under `LYRIC_MSIL_TIR_STRICT=1`, `lambda_bool_if_cond`, `string_concat_operand`, `generic_closure`, `generator_for_loop`, `generator_control_flow`, `generic_extern`, `generic_extern_param`, `stdlib_parity`, `record_eq`, `println_extern_struct_dotnet`, `tuple_pattern_binding`, `tuple_expected_type`, `slice_func_elem`, `list_literal_join`, `pattern_lowering` and `named_arg_eval_order` build and pass.
