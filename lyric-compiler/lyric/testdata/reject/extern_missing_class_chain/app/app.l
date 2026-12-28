package App

// No jar or reference assembly declares this class (#10356).
extern type Missing = "com.example.nope.Missing"

pub func f(): Missing {
  Missing.DEFAULT.after(1)
}

pub func g(x: in Missing): Unit {
  val v = x.make().map(1)
}
