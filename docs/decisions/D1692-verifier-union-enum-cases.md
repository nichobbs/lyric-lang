# D1692: union and enum cases in proofs, and imported callees over them

**Status:** accepted. Closes #10583.

## Context

A callee of another package whose signature named a union or enum was not applied, so a
`@proof_required` caller could not prove a call of it (`V0033`, fail closed since #10383). Cases
were not modelled at all: `Colour.Red` was a field read of an unknown value, even in the proved
file. A source-read imported overload was refused too, although the interface path picks one by
argument count.

## Decision

- An enum, and a union without type parameters whose payloads are integers, `Bool`, `String` or
  other such types, is an SMT datatype with one constructor per case. Floating-point, record,
  sequence and type-parameter payloads are left out: their equality in the solver is not, or is not
  yet known to be, the runtime's.
- An imported package's `pub` unions and enums are admitted to callee signatures under the rule
  records already follow (#10383): one declaration of the name in scope, every import read, every
  payload a known type.
- A case a contract names is resolved in the scope of the package that wrote it. From a package
  interface it is resolved by the constructed value's symbol, never by spelling. From source, a
  qualified name must be a case of that package's own union or enum, and a bare name the single
  such case that no function or module-level value shares. The result is a canonical reference
  `!case.<Type>.<Case>`, which no source can write, and the callee is admitted only if the proof
  reads `<Type>` as that package's declaration.
- In the proved file a bare case resolves only when one union or enum case in scope has the name,
  nothing else does, and every import was read. Every other reading fails closed.
- Imported functions read from source are picked among overloads by argument count, as those read
  from an interface are.

No new diagnostic: every refusal is an existing `V0033` or `V0027`.

## Not covered

Cases of generic unions and of unions with other payloads, package-qualified case names
(`Lib.Colour.Red`) and case patterns in `match` stay unmodelled and fail closed.
