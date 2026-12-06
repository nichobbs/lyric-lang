//! externgeneric_list.l - an instance of a generic `@externTarget` function whose signature is an extern alias of a `List` host class stays
//! on the AST copy on dotnet (docs/70 phase 4c part 9, D1166): the AST lowering holds `ListOf[T]` as `object`, its type arguments
//! erased, where the TIR types it as a concrete `List<string>`, so emitting the instance from TIR would make a `List<object>` where the
//! header promises a `List<string>`.  The instance is refused with its reason and the program runs the same; `msil-via-tir-e2e.sh`
//! runs it both ways.
package ExternGenericListViaTirMsil

import Std.Core

extern type ListOf[T] = "System.Collections.Generic.List`1"

@externTarget("System.Collections.Generic.List`1..ctor")
func newListOfFromSlice[T](source: in slice[T]): ListOf[T] = ()

@externTarget("System.Collections.Generic.List`1.get_Count")
func listOfCount[T](l: in ListOf[T]): Int = ()

func main(): Int {
  val src: slice[String] = ["a", "b", "c"]
  val copy = newListOfFromSlice(src)
  println(listOfCount(copy))
  return 0
}
