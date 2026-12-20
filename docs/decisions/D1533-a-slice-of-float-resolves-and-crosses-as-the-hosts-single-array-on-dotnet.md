# D1533: a `slice[Float]` resolves and crosses as the host's `Single[]` on dotnet (#10219)

**Status:** accepted; implemented. The CLR counterpart of D1526 (the JVM's `float[]`); refines the host-array rule of D699 and D1147.

## Problem

`Marshal.Copy(xs, 0, p, 2)` over a `slice[Float]` was `I0002` ("no host overload fits"): the host signature names the element `System.Single` and `Tir.Build.hostArrayAccepts` compared it with the slice's `Float` by type equality (a `Double` element is the language's own `Double`, so `Copy(double[], ...)` resolved). The crossing itself had no `Single[]` case either: `Msil.TirLower` read the host array's element through `msilTyOf`, which gives the host value type `System.Single`, not the `Float` a slice of floats is an array of.

## Decision

- `hostArrayAccepts` accepts `System.Single` for a `Float` element, as it accepts `java.lang.Float` (D1526).
- The host-array type in `Msil.TirLower` maps its element through `hostPrimitive` first, so a `Single[]` is the `MArray(MFloat)` a `slice[Float]` is, and `CvBoxToHost` is the same array reference as for every other scalar element (D1147).

## Verification

`scripts/ci/msil-via-tir/slice_float_host.l` in `msil-via-tir-e2e.sh`: a `slice[Float]` copied by `Marshal.Copy` into unmanaged memory and read back as the elements' IEEE 754 bit patterns, every function lowered from the typed IR.
