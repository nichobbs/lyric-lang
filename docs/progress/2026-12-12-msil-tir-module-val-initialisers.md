# MSIL on TIR: module value initialisers that call a function lower from the typed IR (docs/70 phase 4c part 19, D1346)

Each `val` with a declared type and a call initialiser becomes a call of a static `__val_init_<name>()` method (source order in the `.cctor` unchanged) whose body the typed IR lowers; the AST lowering is the fallback. First of the prerequisites for skipping AST mono (module value initialisers no longer need AST copies of the generics they call). Fixture `scripts/ci/msil-via-tir/module_vals.l`.
