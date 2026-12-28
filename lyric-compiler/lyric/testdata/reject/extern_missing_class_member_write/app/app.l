package App

// No jar or reference assembly declares this class (#10356).
extern type Missing = "com.example.nope.Missing"

pub func f(x: in Missing): Unit {
  x.name = 1
}
