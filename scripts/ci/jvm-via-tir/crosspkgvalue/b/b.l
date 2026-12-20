package Same.B.Logic

pub record MsgB {
  s: String
}

pub func update(m: in MsgB): MsgB {
  MsgB(s = m.s + "!")
}
