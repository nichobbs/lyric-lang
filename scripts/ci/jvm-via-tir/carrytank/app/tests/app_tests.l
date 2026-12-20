@test_module
package CarryTank.Tests

import Std.Testing
import CarryTank.App
import CarryLib

test "a carried generic over a generic invariant type is called from the application and from its tests" {
  assertEqualInt(CarryTank.App.run(), 6, "10 - 4")
  assertEqualInt(CarryLib.levelOf(CarryLib.consume(CarryLib.newTank("u", 9), 2)), 7, "9 - 2")
}
