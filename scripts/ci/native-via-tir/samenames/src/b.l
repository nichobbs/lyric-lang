package Same.B
interface BIfc {
  func value(): Int
}
pub record Widget {
  n: Int
}
impl BIfc for Widget {
  func value(): Int {
    self.n + 2
  }
}
pub func run(): Int {
  Widget(n = 10).value()
}
