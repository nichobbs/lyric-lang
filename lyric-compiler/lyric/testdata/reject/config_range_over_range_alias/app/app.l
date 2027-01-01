package App

alias Level = Int range 1 ..= 9

config Server {
  level: Level range 2 ..= 3 = 2
}

func main(): Int = 0
