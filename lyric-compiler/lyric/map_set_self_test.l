//! map_set_self_test.l - `m.set(k, v)` on a `Map` (docs/01 section 5.6, D694, #9542).
//!
//! Run by `lyric test` on `--target dotnet`.  The JVM has no lowering for `Map.set` yet (nichobbs/lyric-lang#9600), so this
//! file is not run there; `collection_set_self_test.l` covers `List.set` on both targets.
@test_module
package Lyric.MapSetSelfTest

import Std.Core
import Std.Collections
import Std.Testing

test "Map.set adds and replaces an entry" {
  val m: Map[String, Int] = newMap()
  m.set("a", 1)
  m.set("a", 2)
  m.set("b", 3)
  assertEqualInt(unwrapOr(mapGet(m, "a"), 0), 2, "replaced")
  assertEqualInt(unwrapOr(mapGet(m, "b"), 0), 3, "added")
  assertEqualInt(m.count, 2, "two entries")
}
