# TIR: an `@externTarget` function carries its static or instance hint (docs/70 phase 3c, D1097)

`TFnDecl.externHint` is `"static"`, `"instance"` or empty (from `@externStatic` and `@externInstance`), next to `externTarget` (D1095), so a backend emits the body-less `@externTarget` stubs (266 over the compiler and stdlib closure on MSIL) from TIR alone.
