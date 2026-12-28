# fix(runtime): support current stock network lookup requests

<!-- markdownlint-disable MD013 -->

## Problem and change

Compose-managed containers query their bootstrapped allocation before process start. The old request lacks the `name` field required by Apple Container 1.7.1. Send the legacy `hostname` and current `name` fields together, with the same value, to the network-specific allocator. Keep enhanced namespace selection and both supported response forms. No runtime or SDK pin changes.

## Validation

The request-field regression fails before adding `name`. Ten lookup/bootstrap test methods pass in the enhanced profile. Seventeen lookup, bootstrap and managed-hosts test methods pass with the unchanged stock dependency lock selected. Five lookup test methods also pass in a separate enhanced run with a custom service namespace. The tests check the complete network-specific destination. SwiftFormat, strict SwiftLint and Markdown lint pass. These component results do not qualify a released or live stock 1.7.1 stack.

## Tracking

[Devcontainer issue #117](https://github.com/stephenlclarke/devcontainer/issues/117)
