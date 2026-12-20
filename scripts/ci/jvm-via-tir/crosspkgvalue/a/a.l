package Same.A.Logic

pub record MsgA {
  n: Int
}

pub func update(m: in MsgA): MsgA {
  MsgA(n = m.n + 1)
}
