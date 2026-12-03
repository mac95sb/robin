# RobinInfrastructure v1.1.0 plan

## Goal and release boundary

- Define `RobinInfrastructure` as a Swift-first, declarative way to describe the resources a Robin site needs and map those declarations to hosting-provider capabilities.
- Take inspiration from Effect Alchemy's typed resource composition and Terraform's explicit infrastructure plans, while keeping authoring, validation, and plan generation in Swift.
- Treat v1.1.0 as post-1.0 work. Preserve the Robin 1.0 API and runtime defaults; do not make this a 1.0 release blocker.
- Keep `swift build` deterministic and offline after dependencies resolve. Building may validate declarations and emit a plan, but must not silently create, modify, or delete remote resources.

## Design the public model

- Write a short RFC before implementation. Decide whether `RobinInfrastructure` is a new SwiftPM product/target, a Robin module, or both; define its supported toolchain and Linux/macOS build matrix.
- Model resources as typed Swift declarations with stable logical names, dependencies, configuration, and explicit outputs. Build a typed dependency graph and report duplicate names, cycles, missing references, and unsupported capabilities with source locations.
- Define capability contracts for persistent relational data, key-value storage, object-scoped state (including Durable Objects where supported), WebSockets, static assets, and secrets/configuration. Do not imply that provider-specific features work on every host.
- Separate application-facing resource interfaces from provider implementations. Keep provider selection and configuration explicit, with a useful local-development implementation and a documented production-provider matrix.
- Resolve the scope of “Data” and “Key Value”: identify whether these are separate APIs, whether Robin's existing SQLite-backed `AccountDatabase` and `AccountSet` implement them, and what durability, transaction, consistency, and migration guarantees each API promises.
- Define lifecycle and safety semantics for generated plans: create/update/delete diff, stable resource identity, idempotency, secret redaction, safe defaults, and an explicit approval boundary before applying destructive changes.

## Prove one vertical slice

- Choose one production provider and the smallest end-to-end resource set that validates portability; include the local SQLite/file-backed implementation as the reference behavior.
- Express a Fieldnotes-like service using the proposed Swift DSL, including durable data and, only if the chosen provider can support it, a WebSocket or object-scoped feature.
- Have the SwiftPM build plugin validate declarations and emit a deterministic, machine-readable plan plus provider-specific deployment artifacts into declared build outputs.
- Keep provisioning outside ordinary compilation. If v1.1 includes apply/destroy, make it an explicit SwiftPM command/plugin action with previews, confirmation for destructive changes, and no hidden network access from a build-tool plugin.
- Demonstrate a second provider mapping or a conformance test fixture before claiming the model is provider-portable. Unsupported mappings must fail with actionable diagnostics, never silently downgrade semantics.

## Integrate with Robin and Fieldnotes

- Adapt the current SQLite account persistence behind the new abstraction without changing existing behavior by default.
- Keep authentication, account ownership, transactions, and authorization guarantees explicit; a storage provider must not become an authorization boundary.
- Add Fieldnotes examples showing local development, one production deployment plan, configuration/secrets handling, and provider capability differences.
- Document what remains ordinary app code versus what belongs in `RobinInfrastructure`; avoid turning page or API declarations into provider-specific code.

## Verification and release acceptance

- Unit-test graph validation, stable plan generation, provider capability checks, secrets redaction, and destructive-change detection.
- Test provider adapters against contract tests for durability, isolation, error mapping, concurrency, and lifecycle behavior; use real provider test environments for claimed production features.
- Rebuild, test, serve, export, and deploy the Fieldnotes reference application from a clean generated template using only the documented SwiftPM workflow.
- Verify repeat builds produce identical plans, local development needs no provider credentials, and normal `swift build` performs no remote infrastructure changes.
- Publish DocC API/design guidance, provider support and capability matrix, configuration reference, migration guidance from Robin 1.0, and an explicit v1.1.0 compatibility statement.
- Release only after the RFC decisions and acceptance evidence are complete; keep provider expansion and additional infrastructure primitives out of the first increment unless they are needed to prove the abstraction.

## Open decisions before implementation

- Which production provider is the first supported target, and is Cloudflare Workers/Durable Objects the intended first proving ground?
- Does “within the Swift build pipeline” mean build-time validation and artifact generation only, or should v1.1 also ship an explicit SwiftPM-driven apply workflow?
- Which portable contract is promised for each primitive, especially relational data versus key-value storage, object lifetime/state, and WebSocket connection behavior?
- Is provider selection per site, per resource, or composable across resource groups?
- What is the v1.1 minimum support matrix for Swift version, Linux architectures, and macOS?
