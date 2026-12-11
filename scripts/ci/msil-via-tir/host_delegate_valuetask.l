package HostDelegateValueTaskFixture

extern type NetHandler = "System.Net.Http.SocketsHttpHandler"
extern type NetConnectionContext = "System.Net.Http.SocketsHttpConnectionContext"
extern type NetCancellationToken = "System.Threading.CancellationToken"
extern type NetStream = "System.IO.Stream"
extern type NetMemoryStream = "System.IO.MemoryStream"
extern type NetValueTaskOfStream = "System.Threading.Tasks.ValueTask`1[System.IO.Stream]"

@externTarget("System.Net.Http.SocketsHttpHandler..ctor")
func newHandler(): NetHandler = ()

@externTarget("System.IO.MemoryStream..ctor")
func newMemoryStream(): NetMemoryStream = ()

@externTarget("System.Threading.Tasks.ValueTask`1..ctor")
func newValueTaskOfStream(stream: in NetMemoryStream): NetValueTaskOfStream = ()

@externInstance
@externTarget("System.Net.Http.SocketsHttpHandler.set_ConnectCallback")
func setConnectCallback(
  h: in NetHandler,
  cb: in (NetConnectionContext, NetCancellationToken) -> NetValueTaskOfStream,
): Unit = ()

func handlerWithCallback(): NetHandler {
  val handler = newHandler()
  setConnectCallback(
    handler,
    { context: NetConnectionContext, ct: NetCancellationToken ->
      newValueTaskOfStream(newMemoryStream())
    }
  )
  handler
}

func main(): Int {
  val h = handlerWithCallback()
  println("callback set")
  0
}
