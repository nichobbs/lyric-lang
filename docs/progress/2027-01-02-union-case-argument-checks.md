# Union case construction checks its arguments

A union case construction checked neither argument types nor argument count, so a wrong one reached the backends as an
internal compiler error (I0002). It now reports T0104 and T0110 as a record constructor does (#10713).
