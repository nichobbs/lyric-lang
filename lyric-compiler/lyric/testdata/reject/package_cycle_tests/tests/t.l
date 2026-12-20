@test_module
package CycTests

import Std.Testing
import CycA

test "fa is one" {
  assertEqualInt(fa(), 1, "fa")
}
