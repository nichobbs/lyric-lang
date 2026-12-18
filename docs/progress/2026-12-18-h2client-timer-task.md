# H2Client: a timer task per connection, no reader poll (#9403, D1508)

`Std.HttpEngine.H2Client`'s reader no longer wakes every 50 ms: call deadlines, keepalive and the drained-connection close run on a per-connection timer task that sleeps with `Std.HttpServerHost.semWaitFor` until the next instant and is woken when a call brings it earlier. `H2ClientOptions.pollIntervalMs` is removed. Closes the last item of #9403.
