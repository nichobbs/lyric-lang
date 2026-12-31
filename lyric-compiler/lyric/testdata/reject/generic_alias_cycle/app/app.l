package App

alias A[T] = B[T]
alias B[T] = A[T]

func f(x: in A[Int]): Unit = ()

func main(): Int = 0
