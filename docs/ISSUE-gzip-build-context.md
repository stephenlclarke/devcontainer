# Compose legacy build context decoding

<!-- markdownlint-disable MD013 -->

[Issue #117](https://github.com/stephenlclarke/devcontainer/issues/117) reports a tar checksum UTF-8 error for `DOCKER_BUILDKIT=0 COMPOSE_BAKE=false docker compose build`. The same context works through `docker build`.

An isolated Unix-socket capture with Docker Compose 5.8.1 confirms gzip magic bytes in the build body, `Content-Type: application/x-tar`, and no content-encoding header. The capture used a fresh fixture and a private Docker configuration without registry credentials. The production adapter previously passed compressed bytes to its raw-tar parser. Short compressed fixtures fail with an incomplete-header error; longer bodies can fail while reading the supposed checksum.

Decode gzip before tar validation. Preserve raw input behaviour and all path, link and entry checks. Bound decoded bytes to the gateway's 1 GiB per-request limit. No runtime, SDK or release pins change. Buildx restart-policy support and runtime readiness from issue #117 remain separate work.
