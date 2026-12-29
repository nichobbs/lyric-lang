# Native alias pass removed (#8894 slice 3, part 4)

The native backend no longer rewrites type aliases before the check (D1650).  `impl` targets and interfaces written
through aliases are expanded in the pipeline, `config` field aliases are spelled out for the generated readers, and
T0212 looks through a private alias.  The unused AST type lowering (`typeExprToNType`) is deleted.  This completes
slice 3; dotnet and JVM still expand aliases, and slice 7 removes the shared alias modules.
