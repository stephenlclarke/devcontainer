# fix(runtime): decode gzip archives before safe tar extraction

<!-- markdownlint-disable MD013 -->

## Change

Docker Compose sends a gzip-compressed build context as `application/x-tar`. Detect gzip from the bytes, decode it with the system zlib, then apply the existing tar validator. Validate CRCs and trailers, reject corrupt and truncated streams, accept concatenated members within one 1 GiB budget, and check cancellation during decoding. Raw tar behaviour remains unchanged. The shared validated extraction boundary also applies these checks to compressed container-copy archives. Remove temporary build directories on every exit path.

## Evidence

The two new gzip acceptance and runtime-builder tests fail against the old validation path. The corrected archive and extraction-to-builder tests pass: 15 methods across two suites. Separate cases cover unsafe paths, corrupt CRCs, truncation, trailing bytes, exact decoded limits and concatenated-member limits. The builder fixture verifies extracted Feature files, not just a successful return. An isolated Docker Compose 5.8.1 request capture confirms the actual gzip request shape.

These are component results, not live VM or release qualification. [Issue #117](https://github.com/stephenlclarke/devcontainer/issues/117) remains open for its other failures.
