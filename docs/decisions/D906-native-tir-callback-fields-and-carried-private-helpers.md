# D906: the native TIR lowering constructs foreign records with callback fields and lowers carried private helpers

Status: accepted (docs/70 phase 4a, part 12; D520 slice 62).

## Decision

The last fallbacks of the GPU, draw and game examples in the native fallback report (#8613) lower from TIR.

- **A `foreign record` with a callback-typed field** (`WGPURequestAdapterCallbackInfo`) is laid out and constructed from TIR. The field's value is the closure converted to the declared callback type (`CvCallback`), which `lowerCallback` lowers to the address of a trampoline that unwraps the closure from the callback's userdata slot; the layout holds that address as a plain pointer, so the function pointer is bitcast to the field's `i8*` (`fnPtrAsFieldPtr`). `NRecInfo.fieldCallbackTys` no longer keeps a record off the TIR path. The userdata field takes the closure itself through `CvClosureAsPointer`, as the AST path stores it.
- **A private helper of another package that a carried generic calls** (D273: the AST path copies it into the asking package as `__priv_<Pkg>_<name>__copy`) is named by that spelling in the lowering's call table, and its TIR is the original function's: the instances unit carries every package's non-generic top-level functions (`TirUnitInput.sharedFuncs`), and `tirTry` finds the declaration under the AST copy's name. `examples/native-web`, the breakout app and every GPU, window, text and draw example now lower every function from TIR.

Validated at runtime: `gpu-examples-e2e.sh` (compute, triangle, quad, layers: golden images identical), `text-examples-e2e.sh`, `draw-examples-e2e.sh` (golden images and the frame budget), `window-examples-e2e.sh`, and the headless replay of `game-examples-e2e.sh`, all with the TIR lowering on and no fallback.
