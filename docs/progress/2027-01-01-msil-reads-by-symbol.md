# MSIL lowers name reads from the checker's symbol (#9161)

The .NET backend no longer has its own copy of the bare-name scope rule.

- The initialiser of a module value that reads another module value (`val b = a`)
  takes the value read from the typed IR's symbol.
- The type-name tiers (`resolveTypeFqn` and its helpers, which had no caller
  left), the import-closure maps and the bare-name constant keys are deleted.
- A class signature in an FFI call asks whether the class is declared in Lyric
  (`isLyricDeclaredClassMsil`), not whether a Lyric type of that simple name is
  in scope.
- A literal `val` is inlined and needs no static initialiser even when another
  package declares a literal `val` of the same name.
