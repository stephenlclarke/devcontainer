# Homebrew style failure affects otherwise unrelated updates

<!-- markdownlint-disable MD013 -->

## Problem

The formula's Node version assertion interpolates nested method calls. Current Homebrew flags this under `Homebrew/SimpleInterpolation`. This is the same failure in PR #112 and PR #131, so repeating dependency changes does not fix it.

## Required change

Read the manifest's Node version into a local variable before interpolation. Preserve the exact version assertion. The correction already exists in PR #122, but that PR also has a separate compiled-archive admission failure. Land this independent formula correction without changing or bypassing the archive fingerprint checks.
