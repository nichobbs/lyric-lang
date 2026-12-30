package App

record Secret {
  n: Int
}

alias Hidden = Secret

pub func make(): Hidden = Secret(n = 1)

func main(): Unit {
}
