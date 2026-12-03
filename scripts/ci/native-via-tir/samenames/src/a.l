package Same.A
interface AIfc {
  func value(): Int
}
pub record Widget {
  n: Int
}
impl AIfc for Widget {
  func value(): Int {
    self.n + 1
  }
}
pub func run(): Int {
  Widget(n = 10).value()
}
