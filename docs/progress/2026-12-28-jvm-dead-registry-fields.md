# JVM backend: delete the registry data the AST lowering left behind (#8894, #8895)

The JVM backend lowers every body from the typed IR, so the data its signature
registry and function contexts kept for the deleted AST lowering was written
and never read. It is gone:

- `JvmFuncSig`'s declared-type side channels (return generic arguments, closure
  and record return classes, `Self`/unsigned flags, parameter modes and place
  types, raw parameter and return type expressions) and `JvmCaseField`'s
  generic-argument data;
- the `elem:`, `fieldcls:`, `fnfield:`, `field:` and `bareref:` pseudo-entries
  of the signature registry, and the `~recv~`, `~arity~` and `~callee~` entries
  of the extern-type seed;
- the unread fields of `FuncCtx`, including its alias table;
- `originScopedExternTypes` and its markers (only the AST monomorphiser set the
  annotation it keyed on), and the functions that became unreferenced.

Headers are still built from AST type expressions. Building them from the typed
IR's type declarations is slice 4 of #8894 and follows #10415.

The emitted classes are unchanged: the standard library, `examples/ui-customers`,
`lyric-mq`, `lyric-resilience` and `lyric-conformance` built for `--target jvm`
before and after give byte-identical `.class` entries (the package interfaces
differ only in the compiler's build stamp).

Two tests of `jvm_generic_call_result_cross_package_self_test.l` read the deleted
`JvmFuncSig.recordRetClass` directly (#7194) and went with it; the three tests
that build and run the #6929 and #7195 programs stay.

The registry's parameter names and default expressions and the case fields'
default expressions had no reader either: the typed IR's call and construction
nodes already carry every defaulted argument. The passes that kept them up to
date (`refreshOwnDefaultsJvm`, `refreshMethodDefaultsJvm`) are deleted with them.

With the record-class fallback gone, the bundle-wide constructor registry
(`collectFileCtors`) had no reader, so it went too, with the self-recursive
helpers the deleted fields had fed.

There is no decision record: nothing changes in behaviour or design.
