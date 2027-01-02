# Module values are initialised before `main` (#10701)

A module `val` with a side effect now runs on dotnet, the JVM and native whether or not anything reads it, packages in
dependency order and then declaration order (D1726). `scripts/ci/module-val-init-e2e.sh` checks one package, several
packages and a path dependency on all three targets. Native also hoists the computed values of bundled standard-library
packages, which it did not before.
