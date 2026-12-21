@proof_required(unsafe_blocks_allowed)
package UnsafeUse

func trusted(n: in Int): Int
  ensures: result >= 0
{
  unsafe { assert(n >= 0) }
  n
}
