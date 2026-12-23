//! custom_attr_order_self_test.l - the CustomAttribute table is written in Parent order (ECMA-335 §II.22.10).
//!
//! The CLR binary-searches the table.  Marks on fields and methods are added as each row is lowered, so their coded parents
//! interleave and the writer has to sort them.
@test_module
package Msil.CustomAttrOrderSelfTest

import Std.Core
import Std.Testing
import Msil.Kernel
import Msil.Tables

// Header (24 bytes), then the one present table's row count, then 6-byte rows.
func u16At(buf: in ByteWriter, off: in Int): Int {
  buf.data[off].toInt() + buf.data[off + 1].toInt() * 256
}

test "rows are written in parent order and keep their own constructor and value" {
  val t = newMetadataTables()
  val _a = addCustomAttr(t, CustomAttrRow(parent = hcaMethodDef(1), type_ = 11, value = 1))
  val _b = addCustomAttr(t, CustomAttrRow(parent = hcaMethodDef(3), type_ = 19, value = 2))
  val _c = addCustomAttr(t, CustomAttrRow(parent = hcaField(2), type_ = 27, value = 3))
  val _d = addCustomAttr(t, CustomAttrRow(parent = hcaField(1), type_ = 35, value = 4))
  val buf = bufNew()
  serializeTablesStream(t, 0, buf)
  val expected = [(hcaMethodDef(1), 11, 1), (hcaField(1), 35, 4), (hcaField(2), 27, 3), (hcaMethodDef(3), 19, 2)]
  var i = 0
  while i < 4 {
    val (parent, ctor, value) = expected[i]
    val off = 28 + i * 6
    assertEqualInt(u16At(buf, off), parent, "parent")
    assertEqualInt(u16At(buf, off + 2), ctor, "constructor")
    assertEqualInt(u16At(buf, off + 4), value, "value")
    i = i + 1
  }
}
