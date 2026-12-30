# Restore refuses a partial satellite set

`lyric restore` for a native build downloads and checks every satellite a library's index lists, and refuses a set the
feed serves only part of (`B0085`, naming the missing packages) before writing the lock (docs/76 §8.2, D1656).
`native-satellite-publish-e2e.sh` covers it.
