# Base: patched Nim 2.2.10 with MSVC. The tag says what it is; the digest (the
# registry manifest of that tag, a single-platform image) is what is pulled, so
# a moved tag cannot change the toolchain. To move it: pull the new tag, read
# `docker image inspect <tag> --format '{{index .RepoDigests 0}}'`, and update
# both here.
FROM ghcr.io/coreyleavitt/nim:2.2.10-windows@sha256:9e33e8c0717cc9bee0da6f4911b1ffac8ccb944124f863b5682ff7a5acf0bdc2
