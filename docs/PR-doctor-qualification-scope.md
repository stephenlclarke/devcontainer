# fix(cli): state the scope of doctor readiness checks

<!-- markdownlint-disable MD013 -->

[Issue #117](https://github.com/stephenlclarke/devcontainer/issues/117) reports that doctor declares readiness with an unqualified runtime while Compose fails. The command checks executable availability, version/status exit codes and socket metadata. These checks cannot establish supported runtime behaviour.

Replace the broad pretty-output readiness claim with a local-prerequisite result and an explicit qualification limit. Preserve the checks, exit status and JSON `ready` field. Add `scope: "local-prerequisites"` and `runtimeQualification: "not-assessed"` to JSON so automated readers receive the same limit. Do not infer support or introduce a version ban from a successful version probe.

A regression supplies a successful unknown runtime version and checks the serialized scope and qualification fields. All 14 Doctor test methods pass, including deadline, owned-process cleanup, socket and output cases. The actual CLI also passes pretty and JSON report checks against an isolated fake runtime; no native service was started. Formatting, strict lint and independent source review pass. This correction makes the diagnosis truthful; it does not fix Buildx restart-policy support or qualify a new runtime.
