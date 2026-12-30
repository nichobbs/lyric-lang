# MSIL `@externTarget` stubs are built from the typed IR alone (#8894, D1643)

- The AST front half of the dotnet extern stubs is deleted; stubs, their headers' delegate slots and the async unwrapping all read `TFnDecl`.
- A reflection double-bracket generic alias now builds a typed host instantiation instead of host arguments with empty names.
