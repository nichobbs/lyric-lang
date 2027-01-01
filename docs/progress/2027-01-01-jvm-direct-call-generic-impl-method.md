# A direct call of a generic `impl` method links when the interface call is also made (#10661)

On `--target jvm`, `Plain(n = 2).wrap("d")` failed with `J0010` when `Plain` came from another package and the same package also called `wrap` through an interface value: the instance made for the interface call was counted as a second method of the name. Those instances are now identified by symbol and left out of the overload count.
