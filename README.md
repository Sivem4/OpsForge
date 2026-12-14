# OpsForge

OpsForge is an incident dashboard for tracking work from **Open** through **In Progress** to **Resolved**. Operators can create, edit and delete incidents, check API and database availability separately, and see which API build is responding. If a save succeeds but reloading the list fails, the dashboard preserves the success message and flags stale data.

[Five-minute demo](docs/demo.md#five-minute-walkthrough) · [Local setup](docs/demo.md#cold-start) · [Engineering decisions](docs/architecture.md) · [Release evidence](docs/architecture.md#trace-one-release)

## Run locally

Use a local Linux amd64 Docker Engine 28+ with Compose v2 or newer. Follow the [cold start](docs/demo.md#cold-start) to review the SQL licenses, prepare private credentials and start the stack. Once migrations succeed and the API is ready, open [the dashboard](http://127.0.0.1:8080) on the default port. **Keep it local.** Incident writes have no application authentication.

## How a request reaches SQL

```mermaid
flowchart TD
    Browser["Browser"]
    Web["Web · Nginx serves the React bundle"]
    API["API · ASP.NET Core and EF Core"]
    SQL[("SQL Server 2022 Developer")]
    Job["Migrate · one-shot sqlcmd"]
    Volume[("sql_data")]
    Browser -->|"127.0.0.1:8080 · relative /api and /health requests"| Web
    Web -->|"frontend · opsforge-api:8080"| API
    API -->|"internal backend · incident CRUD"| SQL
    Job -->|"internal backend · initialize and migrate"| SQL
    SQL --- Volume
```

React runs in the browser. TypeScript and Vite produce the static build. Nginx forwards same-origin requests to the .NET 10 API. Only Web publishes a host port in the [base Compose stack](compose.yaml). SQL must pass a connection check before the migrator runs. The API waits for a successful migration and uses a restricted login.

For development, see the [React setup](docs/development.md#react-dashboard-development), [integration test workflow](docs/development.md#continuous-integration) and [container verification](docs/development.md#phase-2-consolidated-verification).

## Delivery and operations

| Question | Where to look |
| --- | --- |
| What can merge and ship? | [GitHub Actions](.github/workflows/ci.yml) checks the backend, frontend, container builds and source security. Only eligible pushes to `main` publish. Trivy gates the release images. [Security policy](docs/security.md) |
| What is running? | A release manifest pins API, Web and Migrator by GHCR digest. [Temporary staging](docs/architecture.md#deployment-lifecycle) verifies those images, signatures, health, CRUD and migration reruns without rebuilding. |
| Can a failed candidate be reversed? | The [recovery drill](docs/architecture.md#deployment-recovery) restores a verified baseline only under narrow migration compatibility and database health conditions. |
| Is the API down or is SQL unreachable? | Compare `/health/live` and `/health/ready`. Follow structured Serilog events and optional OpenTelemetry traces through [Jaeger, Prometheus and Grafana](docs/observability.md). |

## Verification status

The owner reports successful local Compose and release checks, temporary GitHub-hosted staging, both local rollback scenarios and local observability exercises. [Evidence and open checks](docs/architecture.md#trace-one-release) distinguish these results from a release-specific audit. Hosted rollback, independent attestation verification and manual reassessment remain open.

**Azure is a design with local checks.** The Web routing mock passed, and the [Bicep templates](docs/azure-infrastructure.md) passed offline verification. Provider validation, repeat deployment and the [live Container Apps trial](docs/azure-deployment.md) remain pending.

[Development and historical results](docs/development.md) · [Roadmap](docs/roadmap.md) · [MIT License](LICENSE)
