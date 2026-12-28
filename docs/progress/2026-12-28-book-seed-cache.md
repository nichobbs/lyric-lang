# The docs deploy caches its stage-0 seed by release version

`book.yml` cached the stage-0 seed under a hash of files that no longer change,
so it kept restoring an old seed, which broke the deploy after #10392 (#10404
worked around it). It now uses `.github/actions/stage0-cache` like the other
workflows, which keys the cache on the seed's release version.
