# OpsForge roadmap

Phases 0–11 are merged into main. The owner confirmed both local rollback scenarios and reports successful local observability exercises. Hosted rollback, independent attestation verification, manual reassessment and live Azure acceptance remain pending. See the [evidence inventory](architecture.md#verification-inventory). The [architecture](architecture.md) records the topology, verification and release design. Each phase follows the [development workflow](development-workflow.md).

Security requirements apply throughout delivery. Phases 2–6 establish controls at the point where each risk is introduced. Phase 8 extends those controls.

## Phase 0 · Repository Foundation

- **Objective** — Establish the repository conventions and delivery plan.
- **Deliverables** — Public README, agent instructions, architecture proposal, roadmap, development workflow, and baseline Git and editor settings.
- **Acceptance criteria** — Review the approved file scope, relative links, license preservation, and cross-platform Git and editor settings.
- **Learning objectives** — Practice defining acceptance criteria, documenting decisions, and reviewing focused changes.
- **Dependencies** — None.

## Phase 1 · Application Foundation

- **Status** — Complete and merged into main by the owner. Phases 1A, 1B, and 1C passed code review and owner verification. See the [Phase 1C acceptance record](development.md#phase-1c-acceptance) for the frontend and browser verification results.
- **Objective** — Establish a small, locally verifiable application.
- **Deliverables** — ASP.NET Core API, React UI, incident CRUD and statuses, EF Core with SQL Server, backend and database health checks, and version metadata. Select the .NET SDK through `global.json` and explicitly select a Node.js version. Track `package-lock.json` and decide which NuGet dependency lockfiles to commit for deterministic restore.
- **Acceptance criteria** — Follow the development instructions to restore dependencies with the selected toolchains, exercise incident CRUD and status changes, confirm persisted data, and observe health reporting when the database is unavailable.
- **Learning objectives** — Connect the web, API, and persistence layers and understand what health signals tell an operator.
- **Dependencies** — Phase 0.

## Phase 2 · Containerization

- **Status** - Complete and merged into main. [Phase 2A API containerization](development.md#phase-2a-acceptance), [Phase 2B frontend containerization](development.md#frontend-containerization), and [Phase 2C consolidated verification](development.md#phase-2-consolidated-verification) were accepted after owner verification, including the final portable smoke test.
- **Objective** — Build reproducible application images with a small runtime footprint.
- **Deliverables** — Multi-stage API and Nginx frontend images, explicitly versioned base images, a controlled build context, minimal runtime images, and non-root application containers. Evaluate digest pinning and how base image updates will be reviewed.
- **Acceptance criteria** — Build and smoke-test both images. Verify the runtime identities, inspect the build context and image contents, and show that the base image references are explicit.
- **Learning objectives** — Understand image layers, build caching, runtime isolation, and the trade-offs of pinning base images.
- **Dependencies** — Phase 1.

## Phase 3 · Docker Compose and Container Networking

- **Status** - Complete and merged into main after [owner Compose runtime verification](development.md#phase-3-acceptance).
- **Objective** — Run a repeatable local stack with isolated services and durable data.
- **Deliverables** - Compose orchestration, an internal SQL Server network, a named SQL volume, loopback-only web publication, local secret configuration, and a separate EF migration service.
- **Acceptance criteria** - Verify authenticated SQL health and migration completion, then exercise frontend and API health, version, and CRUD through the proxy. Confirm that only the frontend port is published, readiness recovers after SQL recreation and the incident survives on the existing volume.
- **Learning objectives** — Practice service discovery, network isolation, port publishing, volume lifecycle, and local configuration.
- **Dependencies** — Phases 1–2.

## Phase 4 · Continuous Integration

- **Status** - Merged into main. The [first owner CI run](development.md#continuous-integration) passed all four verification jobs.
- **Objective** — Verify changes consistently on pull requests.
- **Deliverables** — GitHub Actions for builds and tests, including integration tests with Testcontainers. Use the selected SDK and Node.js versions, `npm ci`, and deterministic NuGet restoration with locked mode where applicable. Define a controlled dependency update process. Use least-privilege workflow permissions and isolate untrusted pull requests from secrets and privileged jobs.
- **Acceptance criteria** — Demonstrate passing and intentionally failing PR checks. Verify that automated restores honor committed dependency inputs. Verify that untrusted PR jobs cannot access repository or environment secrets, use the automatically provided `GITHUB_TOKEN` with only the minimum required read-only permissions, and cannot execute privileged deployment or publication operations.
- **Learning objectives** — Work with repeatable CI, test isolation, permissions, and failure logs.
- **Dependencies** — Phases 1–3.

## Phase 5 · Artifact Management and Container Registry

- **Status** - Merged into main. The owner confirmed successful [GHCR publication](development.md#first-publication-acceptance).
- **Objective** — Publish traceable, immutable application artifacts.
- **Deliverables** - Publish commit-linked API, web and migration images to GHCR after baseline Trivy scanning. A failed scan, any Critical vulnerability or a High vulnerability with a published fix blocks publication. Reports retain the other findings. A release manifest records all three verified digests.
- **Acceptance criteria** - Verify that PRs skip publication, the scan gate rejects disallowed or failed results, and all three published images can be traced to one commit and retrieved by digest.
- **Learning objectives** — Understand registry permissions, tags, digests, and the role of scanning before publication.
- **Dependencies** — Phases 2 and 4.

## Phase 6 · Continuous Delivery

- **Status** - Merged into main. The owner confirmed local deployment acceptance and successful [temporary staging verification](development.md#automated-staging-verification).
- **Objective** - Deploy the same immutable artifacts across isolated verification environments.
- **Deliverables** - Digest-only deployment Compose, manifest validation, trusted-main staging smoke checks and local deployment from a manually selected manifest.
- **Acceptance criteria** - Trace the temporary deployment to all three published digests. Verify SQL readiness, initial migration, health, release metadata, frontend, CRUD, data preservation across a migration rerun and cleanup. Publication failure skips deployment and verification failure fails the staging job.
- **Learning objectives** — Practice artifact promotion, deployment identity, migration coordination, and release verification.
- **Dependencies** — Phases 3–5.

## Phase 7 · Deployment Reliability

- **Status** - Merged. Both [local rollback scenarios](development.md#verify-deployment-and-rollback) passed with published GHCR releases. Hosted acceptance remains pending.
- **Objective** - Validate recovery behavior under controlled failures.
- **Deliverables** - Verify explicit published baseline and candidate releases, enforce a narrow application rollback policy, and run a recovery drill locally and through manual Actions dispatch.
- **Acceptance criteria** - Demonstrate successful candidate deployment and a separate injected failure with verified restoration. Confirm the exact active digests, application health, the persisted incident and SQL volume identity. Check that unsafe cases require intervention and that each successful scenario removes its temporary project and volume.
- **Learning objectives** — Practice failure detection, rollback decisions, and recovery verification.
- **Dependencies** — Phase 6.

## Phase 8 · DevSecOps

- **Status** - Merged after PR acceptance. Hosted [supply chain verification](security.md) remains pending.
- **Objective** - Extend baseline security into ongoing vulnerability management.
- **Deliverables** — Generate a software bill of materials (SBOM), define triage and remediation ownership, review policy exceptions, and harden runtime and delivery permissions. Extend scanning beyond the Phase 5 publication gate as needed.
- **Acceptance criteria** — Produce an SBOM linked to a release artifact and demonstrate handling a sample finding from detection through disposition. Verify agreed hardening and permission checks.
- **Learning objectives** — Work with SBOMs, vulnerability triage, security policy, and least privilege.
- **Dependencies** — Phases 4–7.

## Phase 9 · Observability and Production Diagnostics

- **Status** - Merged in PR #23. The owner reports successful local [container exercises](observability.md#isolated-exercises).
- **Objective** - Diagnose an application or deployment issue from operational signals.
- **Deliverables** - Structured Serilog logs, correlated OpenTelemetry traces and metrics, an opt-in Docker dashboard and a [diagnostic runbook](observability.md).
- **Acceptance criteria** - Validate safe request and SQL telemetry and confirm readiness, workload continuity and recovery during the isolated SQL and Collector outage exercises.
- **Learning objectives** — Translate symptoms into evidence and build an actionable diagnostic workflow.
- **Dependencies** — Phases 6–8.

## Phase 10 · Azure Cloud Deployment

- **Status** — Merged in PR #29. The owner confirmed local tests and successful merge CI. Independent verification of the selected release and live [Azure trial](azure-deployment.md) acceptance remain pending.
- **Objective** — Verify the delivery model in Azure Container Apps.
- **Deliverables** — One Web image for Compose and Container Apps, a manual migration Job and private Azure SQL connectivity in a disposable, separately authorized trial.
- **Acceptance criteria** — Verify the release digests and attestations, allow and deny paths, revisions, probes, CRUD, data preservation on migration rerun and removal of demo resources.
- **Learning objectives** — Understand cloud identity, registry access, configuration, costs, and managed runtime behavior.
- **Dependencies** — Phases 6–9.

## Phase 11 · Infrastructure as Code

- **Status** — Merged in PR #30. [Resource-group Bicep templates and offline checks](azure-infrastructure.md) passed local verification with Bicep 0.39.26 and zero warnings. Provider validation, repeat deployment and live Azure acceptance remain pending.
- **Objective** — Make the agreed cloud environment reproducible.
- **Deliverables** — Bicep templates and environment parameters for the selected Azure topology.
- **Acceptance criteria** — Validate templates and review proposed changes. Verify repeatability by using the templates to reproduce an environment after separate authorization.
- **Learning objectives** — Practice declarative provisioning, parameter management, and change review.
- **Dependencies** — Phase 10.

## Phase 12 · Portfolio Finalization

- **Status** — [Demo](demo.md) and [release trace procedure](architecture.md#trace-one-release) prepared for review. Owner walkthrough and a complete single-release evidence record are pending. Documentation review does not certify the deferred operational exercises.
- **Objective** — Make the project and its engineering decisions easy to evaluate.
- **Deliverables** — An updated README, a demonstration guide, and verified evidence of the build, delivery, and recovery flow.
- **Acceptance criteria** — A reviewer can follow the documented demo, trace a commit to its deployed artifact, and see the evidence behind the operational claims.
- **Learning objectives** — Explain engineering decisions, trade-offs, and observed results in an interview.
- **Dependencies** — Phases 0–11.
