# MSIL: a function value for a host delegate parameter is re-wrapped as the delegate; F0026 retired (D1474)

A `val`-bound function value, a function reference or a call's result passed where an `@externTarget` parameter is a host delegate is re-wrapped as `{ p -> f(p) }` built as that delegate, instead of being refused (F0026 for generic delegates) or miscompiled (an `InvalidCastException` for `Thread(ThreadStart)`). Fixture `delegate_adapt.l`.
