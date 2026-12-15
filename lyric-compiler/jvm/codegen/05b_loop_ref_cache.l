//! jvm/codegen/05b_loop_ref_cache.l - Jvm.Codegen: loop-scoped caching of an
//! `out`/`inout` place (#8371, D183).
//!
//! An `out`/`inout` parameter is a `Lyric$Ref$<K>` place reference, and the
//! callee reads it through `get()` at each use and writes it through `set(v)`.
//! A callee called with several kinds of place sees several receiver classes at
//! those call sites, so they are megamorphic and the JIT cannot inline them.
//!
//! A loop whose compiled body cannot reach the place by any other path can
//! keep the place's value in the parameter's value slot for the whole loop:
//! one `get()` before the loop, one `set(v)` after it, and the reads and
//! writes in between become plain local loads and stores.  "Cannot reach the
//! place" is decided on the loop's bytecode, not its source, so an overloaded
//! operator or an inlined helper is seen for what it is.  The body may hold
//! only local-slot loads and stores, constants, non-trapping arithmetic and
//! comparisons, conversions and branches that stay inside the loop, and it
//! may touch exactly one place reference.  A call, a field access, an
//! allocation, an array access, a division, a cast, a `return`, a `throw` or
//! a jump out of the loop leaves the loop as it was: the first group is how a
//! second path to the place, an aliasing write or a closure would show up,
//! and the rest can raise an exception, which would skip the write back and
//! lose a write made before a panic (D183).
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Jvm.Lowering
