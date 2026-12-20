# Native: a foreign-record field place lowers from TIR (docs/70 phase 4a)

## What shipped

- `heapFieldPlace` (`llvm_tir.l`) no longer falls back for a field of a by-value record as a place: the address is a GEP into the aggregate the owner's slot (or an enclosing by-value field) holds, found by `arrayPlaceAddr`. `d.w = 100`, `d.h += 2`, `d.user = p` and `d.flags[1] = 9u8` on a `foreign record` local (the only by-value records whose fields are written, D926) lower from TIR, as does passing such a field by reference.
- The last case of `llvm_c_abi_self_test.l` (a foreign record written in place and shared with C, under ASan) now runs through the bridge pipeline (`runWithC`); `runWithCLegacy` and `lowerForLegacy` are deleted, so no suite calls `codegenNativePackage` any more.
