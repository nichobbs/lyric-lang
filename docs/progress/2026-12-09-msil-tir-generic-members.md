# The bodies of generic types' members lower from the typed IR on dotnet (docs/70 phase 4c part 16, D1312)

`TParam` of the generic type or `impl` a member belongs to is the class's `!i` (`TirLowerEnv.genericOwners`), so record methods and `impl[T]` members over generic records and unions lower from TIR (receiver `Box[!0]`, fields and calls through the generic paths). `generic_members.l` pins it. Members with their own type parameters stay on the AST path.
