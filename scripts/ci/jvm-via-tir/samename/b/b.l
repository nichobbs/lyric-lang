package Same.B.Logic

pub record Msg {
  s: String
}

pub func update(m: in Msg): Msg {
  Msg(s = m.s + "!")
}
