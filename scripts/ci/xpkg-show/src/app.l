//! `toString` of the app's own, package-private record through a library's generics (#8652): the renderer is written in a
//! package that can name the record, and names `List` although that package does not import `Std.Collections`.
package XpkgShow.App

import XpkgShow.Lib
import Std.Core

record P {
  x: Int
}

func main(): Unit {
  println(showIt(P(x = 1)))
  println(showList(P(x = 2)))
  println(wrapped(P(x = 3)))
  println(showIt(Some(value = P(x = 4))))
  println(showIt((P(x = 5), "a")))
}
