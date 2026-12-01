# D935: unions and `match` on their cases are lowered from TIR on the JVM (docs/70 phase 4b, slice 4)

Status: accepted; shipped. Slice 4 of the plan of D930.

## Decision

1. **A union of the unit is its base class `Pkg/Union`; a case is `Pkg/Union$Case`**, as `lowerUnion` and the `caseFields` registry have it. A symbol is a union when the package's case table (`PackageBuild.cases`) lists cases for it and the code generator has laid out the first as a class (an enum has no case class and stays a fallback). A value of a union type has the base class as its JVM type, and `Object` once the type has arguments.

2. **Construction** of a case is the record construction of D934 over the case class, with the registered field layout, followed by `checkcast <base>` so the stack says the value is the union: two branches of an `if` or `match` that build different cases join as the union and not as `Object` (the stack-map frame pass merges two different classes to `Object`, which a return or a call then rejects). A nullary case is a `new` each time, as on the AST path.

3. **A case pattern** is `instanceof <case class>`, then each sub-pattern against the field it names: the field is read from a temporary typed as the case class, spilled to a temporary typed as the field, and matched recursively (bindings, literals, ranges, or-patterns, nested cases). A field whose declared type, read from the case's own symbol entry, is a bare type parameter holds an `Object` and is unerased to the sub-pattern's type (`emitUnerase`: the boxed class and its unboxing for a primitive, a cast for a reference), never from the scrutinee's type arguments. A binding is stored at its own JVM type, cast from the type of the value it takes.

4. Not covered, counted as fallbacks with their reason: an enum, a record pattern, unions of another package (`Option` and `Result` of `Std.Core` among them: their symbol entries are not in the unit's TIR, which waits for the cross-package slice), `==` on unions.

## Verification

`scripts/ci/jvm-via-tir/unions.l` is built both ways by `jvm-via-tir-e2e.sh` (plain cases, nullary cases, guards, nested wildcards, a generic union with an `Int` and a `String` payload), with the same output and every function lowered from TIR.
