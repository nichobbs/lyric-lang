# MSIL union case and distinct type shapes are each asked in one place (#8894)

Whether a union case is a singleton (`unionCaseIsSingletonMsil`) and whether a distinct type gets `tryFrom`
(`distinctHasTryFromMsil`) were written out in the token pre-scan, in emission and in the restored-package
registration. Each is now one function in `Msil.Lowering` that all of them call. No behaviour change.
