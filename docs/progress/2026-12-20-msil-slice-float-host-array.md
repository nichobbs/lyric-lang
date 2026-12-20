# A `slice[Float]` crosses to a host `Single[]` on dotnet (D1533, #10219)

`hostArrayAccepts` accepts the CLR's `System.Single` element for a `Float` and the MSIL host-array type reads it as the `float32[]` a slice of floats is, so `Marshal.Copy(slice[Float], ...)` resolves and crosses like the other scalar arrays. Covered by the `slice_float_host` fixture of `msil-via-tir-e2e.sh`. The JVM half was D1526.
