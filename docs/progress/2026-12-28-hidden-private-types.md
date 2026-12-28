# A `pub` generic may name its package's private types (#8546, D1602)

A `pub` generic whose body built a private record, union, enum or distinct type
built in its library and failed in a consumer on `--target dotnet` (`I0004`).
The package interface now declares those types as hidden exports.
`private-helper-carry-e2e.sh` pins them on both targets, including a consumer
with a type of its own under the same name.
