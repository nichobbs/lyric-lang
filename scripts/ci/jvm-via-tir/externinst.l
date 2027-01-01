//! externinst.l - an instance of a generic function at extern types is lowered from the typed IR, which names the host types
//! by their host names, and the calls of it link to that instance (docs/70 phase 3c, D1098).
package Main

import Std.Collections

extern type JObj = "java.lang.Object"

extern type JStr = "java.lang.String"

func keepFirst[T](xs: in List[T]): Int {
  xs.count
}

func main(): Unit {
  val a: List[JObj] = newList()
  val b: List[JStr] = newList()
  println(toString(keepFirst(a) + keepFirst(b)))
}
