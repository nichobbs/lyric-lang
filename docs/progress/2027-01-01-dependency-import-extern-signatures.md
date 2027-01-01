# A dependency's `import extern` names resolve in its signatures (#10618)

An `impl` of a host interface named through `import extern` failed with `T0211` ("dependency does not resolve: T0010 unknown type name") once another package of the build checked it. The checker now binds a dependency's `import extern` names, as symbols of that package, when it resolves the dependency's signatures and `impl`s.
