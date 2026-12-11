package ValueTaskStubFixture

extern type VtString = "System.Threading.Tasks.ValueTask`1[System.String]"

@externTarget("System.Threading.Tasks.ValueTask`1[System.String]..ctor")
func newVtString(s: in String): VtString = ()

func main(): Int {
  println("stub declared")
  0
}
