package App

record Node {
  next: Int
}

wire Graph {
  singleton a: Node = Node(next = b.next)
  singleton b: Node = Node(next = a.next)
  expose a
}

func main(): Int {
  Graph.bootstrap()
  Graph.a().next
}
