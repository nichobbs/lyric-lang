//! thunks.l - the thunks of a public callable's parameter defaults are functions of the TIR (docs/70 phase 3c, D1096): `greet`, `Cfg.scaled` and the two `__lyric_default__` functions all lower from TIR.
package Main

pub func greet(name: in String, punct: in String = "!"): String {
  name + punct
}

pub record Cfg {
  n: Int
}

pub func Cfg.scaled(c: in Cfg, k: in Int = 3): Int {
  c.n * k
}

func main(): Int {
  println(greet("x"))
  println(toString(Cfg(n = 2).scaled()))
  0
}
