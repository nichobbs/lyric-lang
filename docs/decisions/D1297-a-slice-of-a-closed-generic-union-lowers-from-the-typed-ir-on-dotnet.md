# D1297: a slice of a closed generic union lowers from the typed IR on dotnet; the parameter-type fallback names both types (docs/70 phase 4c part 15)

**Status:** accepted; implemented. From the census over the compiler's self-tests: `a parameter of type slice[Std.Core::Option[Int]]` and `slice[Std.Core::Result[Int, String]]` (several functions, `tuple_expected_type_self_test.l` and others).

## Decision

The AST lowering holds a slice of class elements (a record, a union, a slice, an array) as a `List`-backed `object` read through `IList` (D1133, #2539). A closed generic union (`Option[Int]`, `Result[Int, String]`) is a reference of the same kind, but `sliceListElemTy` accepted only `MClass`, `MArray` and `MConcreteList` elements, so the slice had no MSIL type and every function mentioning one stayed on the AST path. `MGenericInst` and `MGenericInstByName` elements now take the same List-backed form.

The `a parameter type that differs from the AST lowering's` reason now names the TIR type and the AST type (`CLIST[TUP(I,I,)]` against `O`), which is what showed what the rest of that family is.

## What is not done

A `List` whose element is a tuple (`List[(Int, Int)]`) is `object` on the AST path (a tuple is not a concrete collection element, `collElemConcrete`), where the typed IR gives a concrete `List<tuple>`. Following the AST needs an erased list representation at about twenty list sites (a receiver typed `object` cast to the erased list at each use, the element cast from `object` on a read); those functions stay on the AST path with the reason above until that is done.

## Verification

`scripts/ci/msil-via-tir/slicegeneric.l` (4 of 4 functions from TIR, identical output on both builds): a `for` over and the `length` of a `slice[Option[Int]]`, an index read of a `slice[Result[Int, String]]`.
