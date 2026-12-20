//! ifaces_implicit.l - interface methods that leave the receiver implicit (`func handle(req: in Request): Response`): the
//! interface is a parameter, result and local type and its methods are called through it from TIR on dotnet (docs/70 phase
//! 4c, D1106); `msil-via-tir-e2e.sh` runs it both ways.
package IfacesImplicitViaTirMsil

pub record Request {
  path: String
}

pub record Response {
  status: Int
  body: String
}

pub interface Handler {
  func handle(req: in Request): Response
}

pub interface Middleware {
  func wrap(req: in Request, next: Handler): Response
}

record Ok200 {
  greeting: String
}

record NotFound {
  code: Int
}

record Logging {
  tag: String
}

impl Handler for Ok200 {
  func handle(req: in Request): Response {
    Response(status = 200, body = self.greeting + req.path)
  }
}

impl Handler for NotFound {
  func handle(req: in Request): Response {
    Response(status = self.code, body = "missing")
  }
}

impl Middleware for Logging {
  func wrap(req: in Request, next: Handler): Response {
    val inner = next.handle(req)
    Response(status = inner.status, body = self.tag + inner.body)
  }
}

func run(h: in Handler, path: in String): Response {
  h.handle(Request(path = path))
}

func choose(found: in Bool): Handler {
  if found {
    Ok200(greeting = "hello ")
  } else {
    NotFound(code = 404)
  }
}

func wrapped(m: in Middleware, h: in Handler): Response {
  val resp = m.wrap(Request(path = "/w"), h)
  resp
}

func main(): Unit {
  val a = run(choose(true), "/a")
  println(a.status)
  println(a.body)
  val b = run(choose(false), "/b")
  println(b.status)
  println(b.body)
  val c = wrapped(Logging(tag = "[log] "), choose(true))
  println(c.body)
}
