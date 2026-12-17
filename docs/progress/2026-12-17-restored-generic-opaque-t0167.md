# A restored generic body that reads an opaque field is carried and T0167 is reported by the typed-IR lowering (D1493)

D1492 held such bodies back; they are now carried, a restored generic opaque type is a type of the MSIL typed-IR lowering (a strict call result of `Opq[Int]` was refused), and a read of its field in a consumer's specialisation is the specified T0167 at the access, not I0004 or M0007. D1491's restored by-reference fixture is added. `generic-opaque-restored-e2e.sh` covers the dot-named and non-dot-named readers, the one-project case and the JVM.
