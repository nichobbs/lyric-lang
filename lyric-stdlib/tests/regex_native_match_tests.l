//! regex_native_match_tests.l - `Std.RegexSafe.tryMatchOne` on `--target native`: the match's positions are in the
//! units `substring` takes (UTF-8 bytes).  Native only, for the byte positions; `regex_safe_tests.l` covers
//! the record on every target.
@test_module
package Std.Regex.NativeMatchTests

import Std.Core
import Std.Testing
import Std.RegexSafe as Rx

test "the positions of a match slice it out of non-ASCII input" {
  val input = "é€ xx!"
  match Rx.tryCompile("x+") {
    case Ok(r) -> match Rx.tryMatchOne(r, input) {
      case Ok(m) -> {
        assertTrue(m.success, "a match")
        assertEqual(input.substring(m.index, m.length), "xx", "the positions slice out the match")
        assertEqual(m.value, "xx", "the matched text")
      }
      case Err(e) -> assertTrue(false, Rx.errorMessage(e))
    }
    case Err(e) -> assertTrue(false, Rx.errorMessage(e))
  }
}
