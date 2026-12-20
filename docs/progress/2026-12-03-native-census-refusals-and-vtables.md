# Native: String.normalize parity and generic-interface upcasts lower from TIR (D1069, D1070)

Docs/70 phase 4a part 20. Two groups left the native AST-path census: `String.normalize` and `isNormalized` are refused from TIR as the AST path refuses them (D1069), and an upcast of a generic record instance to a generic interface instance lowers (D1070). See `docs/decisions/D1069-*.md` and `D1070-*.md`.
