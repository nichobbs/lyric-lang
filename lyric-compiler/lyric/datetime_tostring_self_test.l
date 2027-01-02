//! datetime_tostring_self_test.l — `toString` of a `Std.Time.Instant` is the canonical form of `toIsoString` on
//! every target (#8314, #10719): ISO-8601 UTC, with no fraction when it is zero and else 3, 6 or 9 digits.
//!
//!   lyric test [--target jvm|native] lyric-compiler/lyric/datetime_tostring_self_test.l
//!
//! It runs in the JVM and native self-test scripts as well as the dotnet CI step.
@test_module
package Lyric.DateTimeToStringSelfTest

import Std.Core
import Std.Time
import Std.Testing

record Stamp {
  at: Instant
}

test "toString of an Instant at the Unix epoch is ISO-8601 with no fraction" {
  val inst: Instant = fromEpochMillis(0i64)
  assertEqual(toString(inst), "1970-01-01T00:00:00Z", "epoch-0 iso render")
  assertEqual(toString(inst), toIsoString(inst), "the same form as toIsoString")
}

test "toString of an Instant with a fraction groups it in threes" {
  assertEqual(toString(fromEpochMillis(1000000000000i64)), "2001-09-09T01:46:40Z", "epoch-1e12 iso render")
  assertEqual(toString(fromEpochMillis(1500i64)), "1970-01-01T00:00:01.500Z", "milliseconds")
}

test "interpolation, concatenation, .toString() and a holding record use the same form" {
  val inst: Instant = fromEpochMillis(1500i64)
  val expected = "1970-01-01T00:00:01.500Z"
  assertEqual("${inst}", expected, "interpolation")
  assertEqual("at " + inst, "at " + expected, "concatenation")
  assertEqual(inst.toString(), expected, ".toString()")
  assertEqual(toString(Stamp(at = inst)), "Stamp(at = " + expected + ")", "record field")
}
