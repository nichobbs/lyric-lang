@proof_required
package SumDemo

pub func sumTo(n: in Int): Int
  requires: n >= 0 and n <= 1000
  ensures: result >= 0
{
  var total = 0
  var i = 0
  while i < n {
    i = i + 1
    total = total + i
  }
  total
}
