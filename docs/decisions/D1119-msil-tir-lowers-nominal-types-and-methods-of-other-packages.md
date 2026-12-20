# D1119: Opaque, protected, interface and distinct types of other packages, and the interface and record methods of other packages, are lowered from TIR on dotnet (docs/70 phase 4c, part 6, slice 6)

**Status:** accepted; implemented. Extends D970 and D1106.

## Context

After D1106 the largest group of the ecosystem census named types of other packages: `Std.Http::HttpClient`, `Std.TcpHost::Conn`, `Std.String::StringBuilder`, `Std.Tls::Identity`, `Grpc.Types::...`, and the interfaces of `lyric-cache`, `lyric-ws` and `Std.JsonRpc` (`CacheStore`, `WsHandler`, `RpcTransport`). `msilTyOf` knew records, unions, enums and interfaces only where the code generator had registered a layout for them, which it does for records and unions (constructors, fields, cases) but not for the types that have no fields to construct or match: an `opaque` or `protected` type, an interface, a distinct type.

## Decision

1. **A named type no table covers is a class named after its package and declaration**, which is what the AST lowering gives a declaration of it (`typeExprToMsilCtx` falls through to `MClass(package.Name)`; a distinct type is a class with a `value` field there too). `msilTyOf` derives it from the DefPath key. The checks the TIR lowering already makes against the AST lowering's registered headers, call arguments and results still decide a mismatch: a function whose types the AST lowering gives differently falls back.
2. **A method of an interface or record of another package** is an instance callee: `externOf` finds the token and signature the AST lowering registered under `<package>.<Owner>/<name>/<parameters besides the receiver>`. The key lists the receiver only where the declaration writes `self`, so both counts are tried; a method registered under neither or under both (an overload) is not known and the caller falls back. A call through an interface of another package consults `externOf` as a call of one of the package's own interface methods consults the unit's table.

## Verification

`scripts/ci/msil-via-tir-project/` (`msil-via-tir-project-e2e.sh`) has the library declare an interface with an implicit receiver and an implementation, and the entry package take it, return it and call through it, with no fallback in either package; the ecosystem census reports the groups above gone.
