# The JVM backend links method calls by symbol (#8894, D1713)

The registry keyed `<class>#<method>`, built from the AST by `collectFileSigs` and `registerHeadOnlyImplsJvm`, is
deleted. Method calls, interface calls and interface bridges take their signatures from the typed declarations
(`Jvm.Codegen.jvmMethodCall`), keyed by the called `SymbolId`. The duplicate-name tracking in the TIR lowering goes
with it. A method with a body that names `Self` now has the implementing class in its descriptor, reached through an
interface by the synthetic bridge (protected types excepted, see D1713).
