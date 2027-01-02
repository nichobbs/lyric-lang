# Value-generic construction sites are keyed by node (#8613)

Part of docs/70 phase 3. `valueRecordCtorSites` and `valueUnionCtorSites` are keyed by `NodeId`, and the middle end marks constructions on the checked file before any rewrite that drops node ids (D1735). A case in `value_generic_record_self_test.l` covers a construction in a function whose array length is a named constant.
