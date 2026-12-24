# Package interface format 16 records imports (D1572)

Package interfaces now record the package's imports, whole imports and selectively imported names, and a consumer takes them from the interface for libraries of format 16. Format 15 libraries are read as before, through the contract metadata. `lyric interface` prints the three lists. Deleting the contract reads follows a seed release that writes format 16.
