@proof_required
package NoAssumptions

func clamp(n: in Int): Int
  requires: n >= 1
  ensures: result >= 0
{
  n - 1
}
