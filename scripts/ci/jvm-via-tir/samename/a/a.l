package Same.A.Logic

pub record Msg {
  n: Int
}

pub func update(m: in Msg): Msg {
  Msg(n = m.n + 1)
}
