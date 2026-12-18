//! map_set_self_test.l - `m.set(k, v)` on a `Map` (docs/01 section 5.6, D694, #9542).
//!
//! Run by `lyric test` on `--target dotnet`; `collection_set_self_test.l` covers `Map.set` and `List.set` on both targets
//! (the JVM lowers `Map.set` as `HashMap.put`, #9600).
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
