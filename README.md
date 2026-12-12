# OpsForge

**Build. Ship. Operate.**

OpsForge is a portfolio project about building, delivering, and operating a small .NET and React application. It uses an incident and application health dashboard as the workload for practicing Docker, CI/CD, and production operations.

## Application

- The backend implements incident create, read, update, and delete operations with three statuses, Open, In Progress, and Resolved.
- GET /health/live reports whether the API responds, GET /health/ready checks SQL Server connectivity, and GET /api/version reports the built artifact's version.
- The React dashboard manages incidents and displays API liveness, SQL readiness, and the backend artifact identity. See [React dashboard development](docs/development.md#react-dashboard-development) for local setup.

## Engineering objectives

- Build lean container images and run a local stack with isolated networking and persistent database storage.
- Automate verification and publish versioned images, then promote the same immutable artifacts across environments.
- Exercise deployment verification, recovery, security scanning, and production diagnostics.
- Deploy to Azure and manage the required infrastructure as code.

## Planned stack

| Area | Technologies |
| --- | --- |
| Application | .NET 10, ASP.NET Core, Entity Framework Core, Microsoft SQL Server |
| Web | React, TypeScript, Vite, Nginx |
| Containers and delivery | Docker, Docker Compose, GitHub Actions, GitHub Container Registry |
| Testing, security, and logging | Testcontainers, Trivy, Serilog |
| Cloud and infrastructure | Azure Container Apps, Bicep |

## Project status

Phase 1A was accepted after owner verification of the build, 33 database-independent tests, both LocalDB migrations, five SQL Server integration tests, and manual CRUD with persistence across an API restart.

Phase 1B was accepted after final code review and owner verification of the operational endpoints, with all 69 automated tests passing. The owner also verified build-time version metadata and readiness recovery on the same API process during a dedicated LocalDB outage experiment. See the [Phase 1B verification record](docs/development.md#phase-1b-verification), [roadmap](docs/roadmap.md), and [proposed architecture](docs/architecture.md).

Phase 1C was accepted after final code review, all 28 frontend automated tests passed, and the owner confirmed all 13 browser smoke-test checks. See the [Phase 1C acceptance record](docs/development.md#phase-1c-acceptance).

**Phase 1 · Application Foundation is complete and merged into main.** [Phase 2A · API Containerization](docs/development.md#phase-2a-acceptance) is accepted. Phase 2B frontend containerization and Phase 2C consolidated verification are also accepted. **Phase 2 is complete** after the owner's final portable smoke test on the existing images. See the [Phase 2 verification record](docs/development.md#phase-2-consolidated-verification).

**Phase 3 is accepted.** The owner verified the [local Docker Compose stack](docs/development.md#local-docker-compose-stack), including SQL migrations, incident CRUD through Nginx, readiness recovery and data persistence across SQL container recreation. See the [Phase 3 acceptance record](docs/development.md#phase-3-acceptance).

Phase 4 is merged. The owner's first [continuous integration](docs/development.md#continuous-integration) run passed Backend, Frontend, Container builds and CI Gate.

The owner confirmed the first successful [Phase 5 GHCR release publication](docs/development.md#container-releases). The publication job scans and verifies all three images and records their digest-pinned references in a release manifest.

Phase 6 passed owner verification for [digest-based delivery](docs/development.md#deploy-a-published-release) in local and temporary GitHub-hosted Compose environments.

Both local [Phase 7 rollback scenarios](docs/development.md#verify-deployment-and-rollback) passed with published releases. Hosted rollback acceptance remains pending.

Phase 8 merged after PR acceptance. Hosted [supply chain verification](docs/security.md), including release attestation and reassessment acceptance, remains pending.

Phase 9 adds [structured logs, metrics and distributed tracing](docs/observability.md) with an optional local dashboard and isolated diagnostic exercises. Container runtime acceptance is pending.

Phase 10 adds an opt-in Azure routing mode to the same Web image. The [Container Apps runbook](docs/azure-deployment.md) covers local checks, promotion by digest and an owner-approved, IP-restricted trial. Live Azure acceptance is pending.

## License

OpsForge is released under the [MIT License](LICENSE).
