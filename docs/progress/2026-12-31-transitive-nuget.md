# A local dependency's `[nuget]` packages reach the application (#9095)

`lyric restore` now adds the `[nuget]` entries of every workspace and path dependency to the application's restore,
as it already did for `[maven]` (docs/38 §4). Before, an application that depended on a library with `[nuget]` built
and then failed at run time with `FileNotFoundException`, with neither the managed nor the native assets staged.
The auto-restore check (`nugetAssetsNeedRestore`) counts the dependencies' entries too.
