package App

// No jar or reference assembly declares this class (#10356).
extern type Missing = "com.example.nope.Missing"

pub func f(): Unit {
  val v = Missing.make(1)
}
