# The lyric-cache and lyric-mq suites run on native (#9090)

`scripts/ci/native-backend-self-tests.sh` runs `lyric test --manifest --target native` for both. In lyric-mq, the
"panicking handler releases its claim" case is excluded on native (a panic ends the process there, D-N-003), and the
broker tests collect what a consumer lambda saw in a record, because a native lambda cannot assign a captured variable
(#10539). The other items of #9090 had already shipped.
