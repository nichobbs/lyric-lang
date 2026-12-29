//! `?` in an operand position inside a `protected type` entry: the operands
//! evaluated before it are bound first and its early return leaves the entry
//! with the lock released.  Plain functions are covered by
//! `propagate_hoist_self_test.l`; entries are a separate body kind.
@test_module
package Lyric.PropagateHoistEntryPolaritySelfTest

import Std.Core
import Std.Collections
import Std.Testing

func decode(s: in String): Result[Int, String] {
  if s == "bad" {
    Err("cannot decode " + s)
  } else {
    Ok(s.length)
  }
}

protected type Bag {
  var items: List[Int] = newList()
  entry add(s: in String): Result[Int, String] {
    items.add(decode(s)?)
    Ok(items.count)
  }
  func total(): Int {
    var sum = 0
    for x in items {
      sum = sum + x
    }
    sum
  }
}

test "? as a method-call argument in an entry adds the decoded value" {
  val bag = Bag()
  val first = bag.add("four")
  val second = bag.add("seven!!")
  assertEqualInt(match first { case Ok(n) -> n; case Err(_) -> -1 }, 1, "one item")
  assertEqualInt(match second { case Ok(n) -> n; case Err(_) -> -1 }, 2, "two items")
  assertEqualInt(bag.total(), 11, "4 + 7")
}

test "? in an entry returns Err before the call and releases the lock" {
  val bag = Bag()
  assertEqual(match bag.add("bad") { case Ok(_) -> "ok"; case Err(e) -> e }, "cannot decode bad", "Err propagates")
  assertEqualInt(match bag.add("ok") { case Ok(n) -> n; case Err(_) -> -1 }, 1, "the entry can be entered again")
  assertEqualInt(bag.total(), 2, "only the good value was added")
}
