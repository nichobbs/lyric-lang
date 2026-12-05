# TIR builder: a call on an impl member's concrete type takes the member's defaults (docs/70 phase 3c, D1040)

`buildMethodCall` reads the defaults of the omitted arguments of a call dispatched through an interface from the member the call resolved to, not from the interface method, so another package's `impl` member default (3) is spliced rather than the interface's (2). Found by the JVM CI corpus run with the TIR path on (`jvm_cross_package_collision_self_test.l` test 19, 4b part 8).
