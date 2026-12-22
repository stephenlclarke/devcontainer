# style(release): simplify the Node version interpolation

<!-- markdownlint-disable MD013 -->

## Change

Extract the Node version from the packaged runtime manifest before using it in the formula assertion. This preserves the assertion and fixes the shared `Homebrew/SimpleInterpolation` failure. The patch is taken from PR #122; its runner and compiled-layer admission changes remain separate.

## Validation

All 22 Homebrew boundary tests and 12 release-tool tests pass. The maintained renderer produces syntactically valid Ruby from the existing syntax-only fixture. Homebrew style passes against the rendered formula in a temporary tap: one file inspected, no offences. The temporary tap was removed after the check. This fixture is not a qualified product archive and is not installed or published. Independent source review found no remaining issue.
