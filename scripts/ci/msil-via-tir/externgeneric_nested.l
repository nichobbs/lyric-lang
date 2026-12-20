//! externgeneric_nested.l - an `@externTarget` stub on a closed generic host type whose type argument is itself closed generic
//! (`Dictionary`2[System.Int32,List`1[System.Int32]]`) lowers from TIR (D1476): the arity is read from the head of the name, not from the
//! digits or the backtick inside the type arguments (#10135).
package ExternGenericNestedViaTirMsil

import Std.Core

extern type IntList = "System.Collections.Generic.List`1[System.Int32]"
extern type Groups = "System.Collections.Generic.Dictionary`2[System.Int32,System.Collections.Generic.List`1[System.Int32]]"

@externTarget("System.Collections.Generic.List`1[System.Int32]..ctor")
func newIntList(): IntList = ()

@externTarget("System.Collections.Generic.List`1[System.Int32].Add")
func intListAdd(l: in IntList, x: in Int): Unit = ()

@externTarget("System.Collections.Generic.Dictionary`2[System.Int32,System.Collections.Generic.List`1[System.Int32]]..ctor")
func newGroups(): Groups = ()

@externTarget("System.Collections.Generic.Dictionary`2[System.Int32,System.Collections.Generic.List`1[System.Int32]].Add")
func groupsAdd(g: in Groups, k: in Int, v: in IntList): Unit = ()

@externTarget("System.Collections.Generic.Dictionary`2[System.Int32,System.Collections.Generic.List`1[System.Int32]].get_Count")
func groupsCount(g: in Groups): Int = ()

@externTarget("System.Collections.Generic.Dictionary`2[System.Int32,System.Collections.Generic.List`1[System.Int32]].ContainsKey")
func groupsHas(g: in Groups, k: in Int): Bool = ()

func main(): Int {
  val l = newIntList()
  intListAdd(l, 5)
  val g = newGroups()
  groupsAdd(g, 1, l)
  groupsAdd(g, 2, newIntList())
  println(groupsCount(g))
  println(groupsHas(g, 2))
  println(groupsHas(g, 7))
  return 0
}
