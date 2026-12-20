package ExternAliasFixture

extern type StrList = "System.Collections.Generic.List`1[System.String]"

@externTarget("System.Collections.Generic.List`1[System.String]..ctor")
func newStrList(): StrList = ()

@externInstance
@externTarget("System.Collections.Generic.List`1.Add")
func strListAdd(l: in StrList, s: in String): Unit = ()

@externInstance
@externTarget("System.Collections.Generic.List`1.get_Count")
func strListCount(l: in StrList): Int = 0

func main(): Int {
  val l = newStrList()
  strListAdd(l, "a")
  strListAdd(l, "b")
  println(toString(strListCount(l)))
  0
}
