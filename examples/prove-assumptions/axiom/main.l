@proof_required
package AxiomUse

@axiom
func hostAbs(n: in Int): Int
  ensures: result >= 0

func useTwice(n: in Int): Int
  ensures: result >= 0
{
  val a = hostAbs(n)
  val b = hostAbs(n)
  a + 0 * b
}
