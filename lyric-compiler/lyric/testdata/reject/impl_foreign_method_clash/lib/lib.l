package Clash.Lib

pub record Tag {
  pub label: String

  func greet(): String = "own " + self.label
}
