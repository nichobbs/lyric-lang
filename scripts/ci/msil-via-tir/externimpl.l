//! externimpl.l - the members of an `impl` of an extern CLR interface, lowered from TIR (docs/70 phase 4c, D1473): `Dispose` of
//! `System.IDisposable` mutates the record and calls a free function, and is reached through the record, through an interface-typed
//! binding (a callvirt of the interface's method) and by a plain call.
package ExternImplViaTir

import Std.Core
import Std.Console as Console

extern type IDisposable = "System.IDisposable"

ref record Resource {
  var disposed: Int
  name: String
}

func note(name: in String, n: in Int): String {
  name + ":" + toString(n)
}

impl IDisposable for Resource {
  func Dispose(): Unit {
    self.disposed = self.disposed + 1
    Console.println(note(self.name, self.disposed))
  }
}

func release(d: in IDisposable): Unit {
  d.Dispose()
}

func main(): Unit {
  val r = Resource(disposed = 0, name = "r")
  r.Dispose()
  release(r)
  val d: IDisposable = r
  d.Dispose()
  Console.println(toString(r.disposed))
}
