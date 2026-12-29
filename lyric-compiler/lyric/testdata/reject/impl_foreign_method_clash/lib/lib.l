package Clash.Lib

pub record Tag {
  pub label: String

  pub func greet(): String = "own " + self.label
}
