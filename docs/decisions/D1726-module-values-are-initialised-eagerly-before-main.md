# D1726: module values are initialised eagerly, before `main`

**Status:** accepted. Closes #10701. The ruling is the owner's.

## Context

docs/01 §4.4 said a module `val` is evaluated once, in declaration order, but not when. The JVM ran an initialiser at
class initialisation (so only when its package was first used), dotnet ran it at the first field access of a
`beforefieldinit` class (so not at all when nothing read the value), and native ran only the initialisers of values
that were read.

## Decision

- Module values are initialised before `main`, whether or not anything reads them. `let` stays the lazy form.
- Packages are initialised in dependency order: each after every package it imports, in the order the imports are
  written. Within a package, declaration order. A package that the program's entry package does not import, directly
  or through others, is not initialised.
- dotnet and the JVM: a package's static initialiser first forces those of the packages it imports
  (`RuntimeHelpers.RunClassConstructor`, `Class.forName`), so the order also holds across assemblies and JARs. A host
  class with a static initialiser no longer carries `beforefieldinit`.
- Native: one `<Pkg>.__lyric_init` per package, called from `main` in that order; every module value is registered and
  reached, read or not.
- The standard library's values have no observable effect, so a dotnet build does not force the SDK assembly's
  classes, and a native build does not force the values of bundled standard-library packages.

## Consequence for D218

D218 let a native build leave out a dependency's module `val` initialiser, and the `@library` it names, when nothing
read the value. That clause is superseded: the initialiser runs before `main`, so it and its libraries are part of the
program. The rest of D218 (functions, methods, protected types, impls, field defaults and invariants) is unchanged.

## Not covered

A build with no `main` (a library or a wasm component with exports only) has nothing to initialise eagerly from; its
values are initialised when first used.
