package HostObjectSliceFixture

extern type NetObject = "System.Object"
extern type NetType = "System.Type"
extern type NetMethod = "System.Reflection.MethodInfo"

@externTarget("System.Type.GetType")
func typeOf(name: in String): NetType = ()

@externInstance
@externTarget("System.Type.GetMethod")
func getMethod(t: in NetType, name: in String): NetMethod = ()

@externInstance
@externTarget("System.Reflection.MethodBase.Invoke")
func invoke(m: in NetMethod, target: in NetObject, args: in slice[NetObject]): NetObject = ()

@externTarget("System.String.Join")
func joinObjects(sep: in String, parts: in slice[NetObject]): String = ()

func countOf(xs: in slice[NetObject]): Int {
  xs.length
}

@unsafe_ffi
func main(): Int {
  val noArgs: slice[NetObject] = []
  val t = typeOf("System.Environment")
  val m = getMethod(t, "get_TickCount")
  val _ = invoke(m, NetObject.new(), noArgs)
  println(toString(countOf(noArgs)))
  val two: slice[NetObject] = [NetObject.new(), NetObject.new()]
  println(toString(countOf(two)))
  println(joinObjects("|", two))
  val viaMember = m.Invoke(NetObject.new(), noArgs)
  println("invoked")
  val one: slice[NetObject] = [externAsObject(t)]
  println(toString(countOf(one)))
  0
}
