# D1710: the checker's open-binding tables are keyed by node (#8613)

**Status:** accepted; implemented. Follows D1708 and D1709.

## Context

The tables that settle open type arguments share one key space: a call, an initializer or a pattern recorded in one is looked up in another (`openBindingSites`, `openPropagateOperands`, `unsolvedCallSites`, `genericCallTypeArgSites`, `callParents`, `callExpectedSeen`, `operandBranchCtors`, `methodCallResultExpected`, `localBindingTypeSites`, `hoistOperandTypeSites`). They were keyed by source span, so they had to move to node keys together.

## Decision

All ten are keyed by `NodeId`. Expression and pattern ids come from one counter, so a pattern's id is as unique as an expression's. Id 0 means "no node": nothing is recorded for it, and `0` replaces `""` as the "no open site" value. An `OpenBindingSite` carries its own key.

A recorder that took the call's span to build a key takes the call's node instead.
