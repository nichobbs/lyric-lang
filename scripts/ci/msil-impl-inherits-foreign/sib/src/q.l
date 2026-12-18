package QMq

pub record Msg { id: String }

@pure
pub func allHaveIds(ms: in slice[Msg]): Bool {
  var i = 0
  while i < ms.length {
    if ms[i].id.length == 0 { return false }
    i = i + 1
  }
  true
}

pub interface Queue {
  func publishBatch(ms: in slice[Msg]): Int
    requires: allHaveIds(ms)
}
