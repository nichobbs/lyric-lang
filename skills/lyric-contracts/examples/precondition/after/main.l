@proof_required
package ClampDemo

pub func decrement(n: in Int): Int
  requires: n >= 1
  ensures: result >= 0
{
  n - 1
}
