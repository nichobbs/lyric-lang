@proof_required
package ClampDemo

pub func decrement(n: in Int): Int
  ensures: result >= 0
{
  n - 1
}
