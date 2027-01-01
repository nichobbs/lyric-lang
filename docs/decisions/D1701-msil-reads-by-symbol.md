# D1701: the MSIL backend reads names only through the checker's symbols

## Context

#9161: each backend carried its own copy of the rule "own package, then imports,
then everything" for a bare name.  docs/70 has backends lower from the checker's
resolved symbol.  In `msil/codegen.l` the type-name copy (`resolveTypeFqn`) had no
caller left; the constant copy (`constReadKeyMsil`) was still used to fold a
module value initialised from another one.

## Decision

The fold reads the `XGlobal` symbol of the value's typed initialiser
(`Package::name`) and looks the constant up under that package.  Every
import-scoping structure in MSIL codegen is deleted, and constants are registered
only under package-qualified keys.

## Consequences

The build-wide, first-wins bare constant key is gone, so no read can bind to a
same-named constant of another package.  A literal `val` whose name another
package also uses no longer keeps a redundant `.cctor` store.
