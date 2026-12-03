# Native: String.normalize parity, generic-interface upcasts and protected impl members lower from TIR (D1069-D1071)

Docs/70 phase 4a part 20. Three groups left the native AST-path census: `String.normalize` and `isNormalized` are refused from TIR as the AST path refuses them (D1069), an upcast of a generic record instance to a generic interface instance lowers (D1070), and a call to a protected type's impl member is named from TIR (D1071). See `docs/decisions/D1069-*.md` to `D1071-*.md`.
