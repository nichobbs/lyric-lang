package App

pub interface Show {
  func show(): String
}

alias A = B
alias B = A

impl Show for A {
  func show(): String = "a"
}

func main(): Unit { }
