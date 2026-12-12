# OpsForge architecture

The application and its two images completed Phases 1 and 2. The local Compose topology passed [Phase 3 owner runtime verification](development.md#phase-3-acceptance). See the [roadmap](roadmap.md) for delivery and verification milestones.

## Approved principles

- Keep the incident and health dashboard small and use a single application stack.
- Build each application image once per release and promote those same image digests from staging to production after verification and authorization.
- Establish security and recovery controls when each phase introduces the relevant risk.

## Azure trial design

The [manual trial](azure-deployment.md) promotes one verified release to a disposable Container Apps environment. Only Web can receive external traffic, restricted to one approved IPv4 address. With `OPSFORGE_ROUTING_MODE=azure`, Nginx sends the API app name as Host to internal HTTP ingress. The API and a manual migration Job use separate credentials over a private endpoint to Azure SQL Database. Browser paths stay relative. Compose remains the default.

## Local application architecture

Nginx serves the React frontend and proxies same-origin requests to the `opsforge-api` alias on the `frontend` network. Only Nginx publishes a loopback host port. The API reaches `sql` on the internal `backend` network, which the Compose configuration makes available only to the API, SQL Server and the one-shot `migrate` service. The migration service creates the dedicated database, applies the EF migration script and grants the application login table-level CRUD permissions before the API starts. SQL Server stores its data on a named volume. See [local setup and verification](development.md#local-docker-compose-stack).

```mermaid
flowchart TD
    Browser["User browser"]
    subgraph Compose ["Local Docker Compose"]
        Web["Nginx and React frontend"]
        API["ASP.NET Core API"]
        Database["SQL Server"]
        Volume["Named database volume"]
        Web -->|"frontend"| API
        API -->|"backend"| Database
        Database --- Volume
    end
    Browser --> Web
```

## Continuous integration

GitHub Actions verifies pull requests to `main`, pushes to `main` and manually dispatched runs. Backend and frontend verification run in parallel on separate GitHub-hosted Ubuntu runners. The backend integration fixture owns a temporary SQL Server instance. The container job builds API, web and migration images after both test jobs succeed. `CI Gate` requires all three job results to be successful. See the [CI workflow and acceptance procedure](development.md#continuous-integration).

## Container releases

A trusted push to `main` builds the API, web and migration images once. Container builds verifies the same images that leave the runner in a short-lived archive. After `CI Gate` succeeds, the publication job checks the archive and loaded image identities, scans the images, pushes them to GHCR and verifies the registry digests. The release manifest becomes available after all three pushes and digest checks succeed. See [container releases](development.md#container-releases) for the trust boundary and acceptance procedure.

## Deployment lifecycle

CI establishes that the code and image builds pass verification. Continuous Delivery takes a successfully published release and checks that its exact artifacts can run together. The staging verification job consumes the manifest artifact ID emitted by publication in the same trusted run and attempt. It validates release identity, pulls each image by digest and compares its registry identity and OCI labels with that manifest. The Compose project runs on the GitHub-hosted runner and is removed after verification.

```mermaid
flowchart TD
    Git["Git change"] --> CI["GitHub Actions verification"]
    CI --> Build["Build images once and scan"]
    Build -->|"Scan policy passes"| Registry["GHCR image digests"]
    Registry --> Staging["Temporary Compose deployment by digest"]
    Staging --> Check{"Deployment checks pass?"}
    Check -->|"Yes"| Accepted["Report deployment verification success"]
    Check -->|"No"| Rejected["Report failure and Compose service state"]
```

Build once, deploy many keeps the application image intact across environments. The release manifest supplies image identity. Deployment supplies project name, loopback port and database credentials. Nginx uses relative API routes, so those settings require no frontend rebuild. SQL health gates database initialization and migrations, and the API starts after the migrator succeeds. The smoke check runs through Nginx and verifies that rerunning migrations preserves an existing incident.

The staging check uses a fresh SQL volume and removes it with the temporary project. Local deployments can retain their isolated data and manually select a prior trusted manifest. The operator must assess schema compatibility before reusing a volume with a different release. See the [deployment procedure](development.md#deploy-a-published-release).

## Deployment recovery

The [rollback drill](development.md#verify-deployment-and-rollback) uses the same deployment Compose file and release validation as staging. It performs two scenarios in separate temporary projects. Each scenario verifies the chosen Last Known Good baseline, records an incident, fences application writes, and attempts the candidate on the same SQL container, volume and credentials. A named Docker container provides a project-scoped lock. The procedure checks the migration exit and image identity before starting the verified API and Web containers. It checks SQL health, proxied version and health, frontend assets and the original incident after switching releases.

Eligibility requires an explicit compatibility review and identical SQL and initialization artifacts from the pulled migration images. Before recovery the script fences writes again and rechecks the candidate migration exit status and the original healthy SQL container and volume. A single recovery attempt reruns the identical idempotent forward migration and verifies the exact baseline digests. A rejected candidate remains rejected after recovery. An unverified or incompatible state retains any allocated disposable database for operator inspection.

The manual GitHub workflow verifies an explicitly selected artifact ID and successful publication job from each trusted-main run and attempt. It runs both scenarios on a temporary GitHub-hosted runner with read-only package access. Persistent staging, production promotion policy, Azure and broader diagnostics remain future work.

## Supply chain security

The [software supply chain security policy](security.md) describes the source checks, per-digest SBOMs and attestations, and scheduled reassessment. Keep the release manifest as the deployment contract. The security evidence and signed predicates record how that exact artifact was built and checked.

## Observability

The API writes safe structured request and startup logs to stdout. OpenTelemetry observes completed HTTP and SQL operations, readiness outcomes and process metrics. A bounded export pipeline sends traces and metrics only when configured. The optional local [observability overlay](observability.md) collects traces in Jaeger and provides Prometheus metrics in Grafana. API readiness and liveness continue to report process and SQL health independently of the telemetry backend.

## Public access and deployment safety

Authentication and authorization can remain deferred for local development. Before making an environment publicly accessible, select and verify an appropriate access strategy for its write operations at the API boundary. Options include authenticated and authorized writes, a read-only public demonstration, or restricting network access to the write-capable environment. Public users must never have unrestricted data-modifying access.

The first real deployment requires an approved database migration strategy, basic deployment verification, defined failure handling, and a documented recovery procedure. Assess whether the application versions involved can operate against the database schema before and after migration. Restoring an earlier application image only replaces the application artifact. Database recovery requires a separate, planned procedure when the schema or data must change.

## Deferred decisions

- Hosting for the first delivery environment and the production database strategy.
- Production migration execution, sequencing, and database recovery.
- Application authentication and authorization or other access controls for a public demonstration.
- Deployment identity, credential provisioning, and environment authorization mechanisms.
- Environment-specific frontend settings beyond the relative API routes and recovery policy for persistent environments.
