//! paramdefaults.l - calls of public callables that leave out a defaulted argument (docs/70 phase 3c): `greet`, `Cfg.scaled` and `main` all lower from TIR.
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
