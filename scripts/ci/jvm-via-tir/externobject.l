//! externobject.l - `externAsObject(x)` lowers from the typed IR: the upcast of an extern value to the root object is the operand itself (D212).
@unsafe_ffi
package Main

extern type JSb = "java.lang.StringBuilder"

extern type JObj = "java.lang.Object"

func asObj(s: in JSb): JObj {
  externAsObject(s)
}

func main(): Unit {
  val sb = JSb.new()
  val o = asObj(sb)
  println("[" + o.toString() + "]")
}
