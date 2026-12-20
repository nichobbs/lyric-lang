# MSIL: the unreachable async out/inout instance fallback is removed and a refused async instance is pinned (docs/70 phase 4c part 21, D1394)

D1391's header check for an async instance with an `out` or `inout` parameter is deleted: such a function is T0183, so no instance exists. `async_instance_refused` pins that a refused async instance (a state machine with a local of a function type that returns a task) is reported as I0004 naming the instance and the reason in a strict build. The MSIL fallback census on main has no refusal left, only the AST monomorphiser's copies (#8613).
