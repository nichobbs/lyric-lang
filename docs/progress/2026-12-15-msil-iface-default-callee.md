# MSIL: an interface method with a default body keeps its callee (follows D1419 and D1426)

The builder builds each interface default body as a member (D1419), so `Mapper.again` is both an interface method and a function of the unit. `msil/codegen.l` counted it as a second method of that name and did not register the interface callee, so `msil-via-tir-e2e.sh` `iface_generic_methods` fell to 14 of 15 (`a call of a generic method of an interface the code generator does not know`). The method's own symbol is no longer counted as a duplicate of itself.
