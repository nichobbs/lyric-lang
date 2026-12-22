# Two dependencies that provide one package name are B0065 (#10294)

Two path dependencies each declaring `package Shared` gave I0002 ("a call the checker did not resolve") on dotnet and built silently on the JVM, where the source collector kept one of the two and dropped the other. The CLI's dependency resolution now walks the dependency graph, including restored registry packages, and reports `error[B0065]` naming both origins; a dependency reached twice through one directory counts once. Project packages that declare another name than their manifest entry were already B0013.

Callers that hand packages to the compiler's bridge API directly, not through the CLI, still see I0002.
