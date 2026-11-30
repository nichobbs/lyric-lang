# D910: a unit's AST copy of a generic instance is bound to the instance the unit calls

Status: accepted (docs/70 phase 4a, part 13); corrects D907.

## Decision

D907 read the sharing of `heading__Msg` between `heading[Customers.List.Logic.Msg]` and `heading[Customers.Edit.Logic.Msg]` as an AST-path miscompile and refused the AST copy for every instance whose AST-style name was used more than once in the bundle. Reproducing the UI app (`lyric-ui/native/host/examples/customers`, which strict mode, D909, failed on arm64) showed that was wrong in two ways:

- The AST path puts the copy of a generic in the package that asks for it, so each package has its own `heading__Msg`, and each is correct for that package's call. There is no AST miscompile there. The defect was on the TIR side: the unit's copy was lowered from whichever colliding instance came first in the instances package, which could be another package's, and `tirTry` rightly refused the substitution (the signatures differ).
- Refusing the name for both instances left them with no IR name at all (the on-demand route needs the generic's declaration, which the AST monomorphiser removes once it has specialised it), so strict mode reported "a call with no IR name" and "no TIR body" for them.

`registerTirInstanceFns` now binds the unit's copy to the instance the unit's own code calls (`LlvmTir.tirDirectCalleeIds` over the unit's functions). One called instance with that AST name: the name stands for it. None: harmless, as before. Two called instances in one package (a real collision, where the AST path itself shares one copy for two different types): the name stands for neither, as in D907.

The `instnames` fixture (two packages, one `Msg` each, one generic) stays: it covers the per-package case that fell over.

A second pass handles an AST copy whose name the spelling does not reproduce (`start__in__Ui_Grid__Customer` for `Grid.start[Customer]`, where the AST monomorphiser spells the argument with a mode prefix): an instance the unit calls that no copy was matched to takes the one unit-package copy of its generic that no instance claimed, when no other unmatched instance of that name and arity competes for it.
