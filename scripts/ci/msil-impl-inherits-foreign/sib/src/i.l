package QImpl

import QMq

pub record Q { n: Int }

impl QMq.Queue for Q {
  func publishBatch(ms: in slice[QMq.Msg]): Int {
    ms.length
  }
}

func main(): Unit {
  val q = Q(n = 0)
  val a: slice[QMq.Msg] = [QMq.Msg(id = "a"), QMq.Msg(id = "__IDB__")]
  println(toString(q.publishBatch(a)))
}
