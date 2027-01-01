# Caller-side precondition checks against built libraries (#10393)

Interface format 19 records a library's caller-side entry points as hidden exports, so a violated `requires:` in a
built library or the standard library now names the caller's line on dotnet and native (D1687). Older libraries keep
the callee-side check. Record methods, generic functions and by-reference arguments of a built library still check in
the callee, except that the standard library's generic functions are instantiated from source and check at the caller.
