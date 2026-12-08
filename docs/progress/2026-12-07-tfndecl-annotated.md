# 2026-12-07: `TFnDecl.annotated` (D1233)

The hidden-export marker of D1222 is now computable from a TIR function declaration alone: `isPublic`, the name and `annotated`. `CvCallback` needs no payload (the call node holds the callee and argument index).
