# The verifier no longer maps unmarked dot-named keys

A library with an interface older than format 15 is refused at load (I0014, D1571), so the verifier's lookup no longer files a dot-named function under an unmarked member key (D1563 item 6, for this reader).
