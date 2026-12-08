# D1259 - the MSIL TIR lowering calls the members of host value types on their address

**Status:** accepted; implemented (docs/70 phase 4c part 13). The "value-type receivers" family of #9859 (`DateTime.AddDays`, `AddMonths`, `AddYears`, `ToString`, `ToUniversalTime`, `TimeSpan.TotalSeconds`, `TotalMilliseconds`, `DateTimeOffset.UtcDateTime`, `ToUnixTimeMilliseconds`).

## Decision

An instance member of a host struct takes its receiver by address and is called with `call`, not `callvirt`. `hostCallPlanMsil` no longer refuses a value-type receiver: it plans the call with `planResolvedInstanceAutoFfi`'s `valueTypeRecv` form (the AST lowering's own), and `lowerHostCall` stores the receiver value in a temporary and passes `ldloca` of it (`hostValueReceiver`), so the method sees a copy as it does on the AST path. Setters of a struct property stay unplanned (a write through a temporary would be lost).

## Verification

`msil-via-tir/externtypes.l` now lowers 7 of 7 (`DateTime.Year`, `TimeSpan.Minutes` read on a struct returned by a TIR function); the library census no longer lists these members.
