//! `toSlice` of a `buffer[T]` inside a member of a generic record (D1523): the element type is erased on the JVM, so the member reads
//! whichever storage the buffer has (a primitive array from a concrete caller, a list from an erased builder) through `__lyricBufToObjs`.
//! JVM-only: MSIL refuses a member of a generic record whose result is `slice[T]` (strict mode), so there is no MSIL form of this case.
//!
//!   lyric test --target jvm lyric-compiler/jvm/buffer_erased_slice_jvm_self_test.l
@test_module
package Jvm.BufferErasedSliceJvmSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.Buffer

ref record Holder[T] {
  var items: buffer[T]

  func asSlice(self: in Holder[T]): slice[T] {
    toSlice(self.items)
  }

  func lengthOf(self: in Holder[T]): Int {
    self.items.length
  }
}

func holderOf[T](n: in Int, v: in T): Holder[T]
  where T: Plain
{
  Holder(items = filled(n, v))
}

test "a slice taken from an erased member holds the elements" {
  val h = holderOf(3, 6)
  val s = h.asSlice()
  assertEqualInt(s.length, 3, "length")
  assertEqualInt(s[2], 6, "element")
  assertEqualInt(h.lengthOf(), 3, "length of the holder")
}

test "a Byte slice taken from an erased member keeps unsigned values" {
  val hb = holderOf(2, 200u8)
  val sb = hb.asSlice()
  assertEqualInt(sb[1].toInt(), 200, "Byte element")
}

test "a Double slice taken from an erased member" {
  val hd = holderOf(2, 2.5)
  val sd = hd.asSlice()
  assertTrue(sd[0] == 2.5 and sd.length == 2, "Double elements")
}
