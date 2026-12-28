# Stock Compose startup sends the old network lookup field

<!-- markdownlint-disable MD013 -->

## Problem

[Issue #117](https://github.com/stephenlclarke/devcontainer/issues/117) reports that Docker Compose services fail before start on stock Apple Container 1.7.1 with `no name data in message`. The managed-hosts path queries this network's allocator using the pinned older SDK, which sends `hostname`. Apple 1.7.1 reads `name` for the same lookup route.

## Required behaviour

Send identical `hostname` and `name` fields in one lookup request. Keep the allocator bound to the selected network, plugin and runtime namespace. Decode the singular stock response and the enhanced attachment-list response, preserving missing allocations, invalid-data errors and transport failures. Keep the existing allocation-identity checks before starting the process.

## Scope

This fixes lookup interoperability while retaining the pinned stock and enhanced dependency graphs. The separately reported Buildx restart-policy limitation, legacy build-context tar error and full stock 1.7.1 release qualification require their own evidence. They are not resolved by this request-field fix.
