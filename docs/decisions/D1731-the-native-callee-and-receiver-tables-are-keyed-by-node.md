# D1731: the native callee and receiver-class tables are keyed by node (#8613)

**Status:** accepted; implemented. Follows D1730.

## Context

Native's reachability walk read `SymbolTable.memberRecvClasses` by the receiver's span and qualified the bare calls of parameter defaults with `SymbolTable.calleeSites`, keyed by the callee's span. `memberRecvClasses` also held entries for the JVM (case patterns, generic interface results, `List` receivers) that no backend had read since the AST lowerings were deleted; MSIL and JVM discard the table.

## Decision

`calleeSites` is deleted; native takes each call's resolved function from `calleeByNode` (`MiddleEndOptions.calleeNodesOut`). `memberRecvClasses` is keyed by the receiver's `NodeId` and holds only the receiver classes; the unread entries and their key functions are deleted. Native reads both on the file that was checked, so ids match.
