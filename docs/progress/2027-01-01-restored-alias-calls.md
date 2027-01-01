# Calls through a restored dependency's alias (#8894)

A dot-named call through an alias that a restored dependency declares (`pub alias Pick = Seed`, then `Pick.base()`) failed on dotnet with an internal error (I0002): only a project's own source files were read for aliases. The check front end now also reads the aliases of the packages a file imports. Project tests for a lambda typed by another package's alias (MSIL, JVM, native) and an alias of a renamed-import type (native) are added, plus a restored-dependency alias case on MSIL.
