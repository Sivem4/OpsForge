# OpsForge architecture

Follow [one incident](demo.md) from the browser into SQL, then [trace a release](#trace-one-release) from Git to its running containers. The three release images are API, Web and Migrator. SQL Server is a separate pinned dependency.

## Approved principles

- Keep the incident and health dashboard small and use a single application stack.
- Build each application image once per release and use those digests for temporary staging. Any further promotion needs separate authorization.
- Establish security and recovery controls when each phase introduces the relevant risk.

## Azure trial design

The proposed [manual trial](azure-deployment.md) would promote one verified release to a disposable Container Apps environment. Only Web can receive external traffic, restricted to one approved IPv4 address. With `OPSFORGE_ROUTING_MODE=azure`, Nginx sends the API app name as Host to internal HTTP ingress. The API and a manual migration Job use separate credentials over a private endpoint to Azure SQL Database. Browser paths stay relative. Compose remains the default.

[Resource-group Bicep modules](azure-infrastructure.md#supported-transitions) describe the desired infrastructure. The operator controls the transition from closed Web to restricted access, manual migration, internal API and active Web routing. Provisioning order cannot prove SQL grants, Job completion or readiness. Incremental reapplication can change properties on resources it touches. Check drift before repeating an operation. Local compilation and the routing mock passed. Provider validation, repeat deployment and live acceptance are pending.

## Local application architecture

Nginx serves the React frontend and proxies same-origin requests to the `opsforge-api` alias on the `frontend` network. Only Nginx publishes a loopback host port. The API reaches `sql` on the internal `backend` network, which the Compose configuration makes available only to the API, SQL Server and the one-shot `migrate` service. The migration service creates the dedicated database, applies the EF migration script and grants the application login table-level CRUD permissions before the API starts. SQL Server stores its data on a named volume. See [local setup and verification](development.md#local-docker-compose-stack).

See the [local network diagram](../README.md#how-a-request-reaches-sql). When React posts an incident, EF Core commits the row before the API sends 201. The [controller](../src/OpsForge.Api/Incidents/IncidentsController.cs) returns a relative Location so the client can retrieve it through the same Web origin even when the internal host differs. A connection lost after commit leaves the client uncertain. The dashboard refreshes the list instead of automatically resubmitting the write.

The [API](../src/OpsForge.Api/Dockerfile), [Web](../src/OpsForge.Web/Dockerfile) and [migration](../docker/migrations/Dockerfile) builds separate build tools from runtime files. This reduces runtime dependencies but makes in-container debugging less convenient. Non-root users limit process privileges. The base stack also drops Linux capabilities for Web and API. Network isolation keeps SQL off host ports, but anyone with access to Web can still write incidents.

The migrator runs packaged, idempotent SQL with elevated database permissions and checks the restricted login. Only the API needs ongoing CRUD access to `dbo.Incidents`. The price of separating privileges is an explicit startup dependency and a failed migration blocking API startup. Web can serve static content before the API is ready.

## Continuous integration

GitHub Actions verifies pull requests to `main`, pushes to `main` and manually dispatched runs. Backend and frontend verification run in parallel on separate GitHub-hosted Ubuntu runners. The backend integration fixture owns a temporary SQL Server instance. The container job builds API, web and migration images after both test jobs succeed. `CI Gate` requires four successes, including the parallel locked-dependency and tracked-secret checks. [CodeQL](../.github/workflows/codeql.yml) runs separately. See the [CI workflow and acceptance procedure](development.md#continuous-integration).

## Container releases

A trusted push to `main` builds the API, web and migration images once. Container builds verifies the same images that leave the runner in a short-lived archive. After `CI Gate` succeeds, the publication job checks the archive and loaded image identities, scans the images, pushes them to GHCR and verifies the registry digests. The release manifest becomes available after all three pushes, registry checks, provenance and SBOM attestations succeed. See [container releases](development.md#container-releases) for the trust boundary and acceptance procedure.

## Deployment lifecycle

CI establishes that the code and image builds pass verification. Continuous Delivery takes a successfully published release and checks that its exact artifacts can run together. The staging verification job consumes the manifest artifact ID emitted by publication in the same trusted run and attempt. It validates release identity, pulls each image by digest and compares its registry identity and OCI labels with that manifest. The Compose project runs on the GitHub-hosted runner and is removed after verification.

```mermaid
flowchart TD
    Trigger["PR to main, main push or manual CI"] --> B["Backend"]
    Trigger --> F["Frontend"]
    Trigger --> S["Locked dependencies and tracked secrets"]
    B --> C["Container builds"]
    F --> C
    B --> G["CI Gate"]
    F --> G
    S --> G
    C --> G
    G -->|"All four passed on eligible main push"| P["Publish release images · verify transfer and scan"]
    C -->|"Same run and attempt · image archive"| P
    P -->|"Trivy gate passes"| R["GHCR · API, Web and Migrator digests"]
    R --> A["Bind SBOMs and attest digests"]
    A --> M["Upload release manifest"]
    M -->|"Successful publication"| V["Temporary staging by digest"]
    M -.->|"Two selected releases · separate manual dispatch"| D["Rollback drill"]
```

The [CI workflow](../.github/workflows/ci.yml) evaluates the gate even after a failed dependency. PR and manual CI runs stop before publication. The publish job needs both the gate and container builds. The steps from transfer through manifest upload belong to that single job. Scanning blocks any Critical, any High with a fix and invalid or failed scans. A signing failure can leave registry objects without a completed release. The [manual drill](../.github/workflows/rollback-drill.yml) has its own trusted-run checks and no automatic staging trigger.

Build once, deploy many keeps the application image intact across environments. The release manifest supplies image identity. Deployment supplies project name, loopback port and database credentials. Nginx uses relative API routes, so those settings require no frontend rebuild. SQL health gates database initialization and migrations, and the API starts after the migrator succeeds. The smoke check runs through Nginx and verifies that rerunning migrations preserves an existing incident.

The staging check uses a fresh SQL volume and removes it with the temporary project. Local deployments can retain their isolated data and manually select a prior trusted manifest. The operator must assess schema compatibility before reusing a volume with a different release. See the [deployment procedure](development.md#deploy-a-published-release).

## Trace one release

A Git SHA identifies source. A tag is a movable label. Use the registry manifest digest for a pull, then compare the container's local image ID with the verified image on that host. Neither a green workflow nor an API version response identifies all three running images.

**Evidence boundary.** [Run 48845369298](https://github.com/Sivem4/OpsForge/actions/runs/48845369298) is a historical reference from before Azure routing. The Phase 11 merge commit `9afba152f565beed93ce365f2ba6735837ac83be` is a local source checkpoint. No matching run, attempt or evidence bundle for that commit is recorded here. Do not join these two records.

For one current release, follow these steps with authorized read access. Record every row against the same SHA, run and attempt.

| Step | Evidence to collect | What to compare |
| --- | --- | --- |
| 1. Source | In Actions, open a successful **OpsForge CI** push to `main` in Sivem4/OpsForge. Record the full commit SHA, run URL, ID and attempt. | Check the event, repository and successful **Publish release images** job for that attempt. |
| 2. Manifest | Record the artifact ID and checksum for `opsforge-release-<run-id>-<attempt>`. Extract `release-manifest.json` outside Git. | Check the downloaded archive against the artifact digest. Use [Read-ReleaseManifest.ps1](../scripts/deployment/Read-ReleaseManifest.ps1) with `-Path`, `-Repository Sivem4/OpsForge`, `-ExpectedCommitSha`, `-ExpectedRunId` and `-ExpectedRunAttempt` from step 1. |
| 3. Images | Record `images.api.reference`, `images.web.reference` and `images.migrate.reference`. | Match the publication summary to each full GHCR reference ending in `@sha256:` and 64 hex digits. Check the platform and OCI labels using the [release procedure](development.md#container-releases). |
| 4. Supply chain | Get `opsforge-release-security-<run-id>-<attempt>` from the same job. Record its ID and verify the three CycloneDX file hashes against `security-evidence.json`. | Match each subject digest and verify provenance and SBOM predicates using the [signature procedure](security.md#release-identity-and-provenance). |
| 5. Staging | Record the **Verify published release in temporary staging** job URL and conclusion for this attempt. | Check its exact manifest artifact ID, signature checks and deployment result. [Deployment checks](../scripts/deployment/Deployment.Common.ps1) compare pulled identities, container image IDs and version fields. Look for actual observations before quoting values. |
| 6. Runtime | For a separately authorized [local deployment](development.md#deploy-a-published-release) of the same manifest, record container image IDs including the exited migrator and GET `/api/version` through Web. | Compare `version`, `commitSha` and `buildTimestampUtc` with `applicationVersion`, `commitSha` and `buildTimestampUtc`. Label local evidence separately. It cannot reconstruct a removed staging container. |

The workflow requests 30 days of retention for the manifest and security evidence. If an artifact expired or a log omits an ID, mark that field unavailable. Select another complete release for a fresh trace. Never derive missing digests from tags.

### Verification inventory

| Area | Available evidence | Still open |
| --- | --- | --- |
| Local stack | [Owner Compose checks](development.md#phase-3-acceptance) cover CRUD, readiness recovery and data after SQL recreation. | A fresh walkthrough is a separate observation. |
| Release and delivery | Owner confirmed [publication](development.md#first-publication-acceptance), local deployment and [temporary staging](development.md#automated-staging-verification). | A single matched bundle covering steps 1–6 above. |
| Recovery | Owner confirmed candidate success and controlled rejection with local recovery. | Hosted rollback drill. |
| Security | Source, image, attestation and [reassessment workflows](security.md#reassess-a-published-release) are implemented. | Independent signature verification and manual reassessment. SQL Server is outside the three release scans. |
| Diagnostics | Owner reports local Docker acceptance of the [isolated exercises](observability.md#isolated-exercises). | No specific latency or trace retention guarantee. |
| Azure | Local routing regression and offline [Bicep checks](azure-infrastructure.md#local-review) passed. | Provider validation, repeat deployment and live trial. |

For earlier records see [operational endpoints](development.md#phase-1b-verification), [browser checks](development.md#phase-1c-acceptance), [API image](development.md#phase-2a-acceptance), [Web image](development.md#frontend-containerization) and the [roadmap](roadmap.md). These observations belong to the versions tested at the time.

## Deployment recovery

The [rollback drill](development.md#verify-deployment-and-rollback) uses the same deployment Compose file and release validation as staging. It performs two scenarios in separate temporary projects. Each scenario verifies the chosen Last Known Good baseline, records an incident, fences application writes, and attempts the candidate on the same SQL container, volume and credentials. A named Docker container provides a project-scoped lock. The procedure checks the migration exit and image identity before starting the verified API and Web containers. It checks SQL health, proxied version and health, frontend assets and the original incident after switching releases.

Eligibility requires an explicit compatibility review and identical SQL and initialization artifacts from the pulled migration images. Before recovery the script fences writes again and rechecks the candidate migration exit status and the original healthy SQL container and volume. A single recovery attempt reruns the identical idempotent forward migration and verifies the exact baseline digests. A rejected candidate remains rejected after recovery. An unverified or incompatible state retains any allocated disposable database for operator inspection.

The manual GitHub workflow verifies an explicitly selected artifact ID and successful publication job from each trusted-main run and attempt. It runs both scenarios on a temporary GitHub-hosted runner with read-only package access. Hosted drill acceptance remains pending. Restoring application images does not undo schema changes or recover lost data.

## Supply chain security

The [software supply chain security policy](security.md) describes the source checks, per-digest SBOMs and attestations, and scheduled reassessment. Keep the release manifest as the deployment contract. The security evidence and signed predicates record how that exact artifact was built and checked.

## Observability

The API writes safe structured request and startup logs to stdout. OpenTelemetry observes completed HTTP and SQL operations, readiness outcomes and process metrics. A bounded export pipeline sends traces and metrics only when configured. The optional local [observability overlay](observability.md) collects traces in Jaeger and provides Prometheus metrics in Grafana. API readiness and liveness continue to report process and SQL health independently of the telemetry backend.

During an outage, compare `/health/live` with `/health/ready`. A responsive API can return 503 for SQL readiness without needing a process restart. Correlate route and request IDs in JSON logs with a sampled trace and SQL spans, then check aggregate latency. Export queues are bounded to protect request handling. A Collector outage can lose spans even when writes succeed.

## Public access and deployment safety

Authentication and authorization can remain deferred for local development. Before making an environment publicly accessible, select and verify an appropriate access strategy for its write operations at the API boundary. Options include authenticated and authorized writes, a read-only public demonstration, or restricting network access to the write-capable environment. Public users must never have unrestricted data-modifying access.

The first real deployment requires an approved database migration strategy, basic deployment verification, defined failure handling, and a documented recovery procedure. Assess whether the application versions involved can operate against the database schema before and after migration. Restoring an earlier application image only replaces the application artifact. Database recovery requires a separate, planned procedure when the schema or data must change.

## Deferred decisions

- Persistent hosting and the production database strategy.
- Production migration execution, sequencing, and database recovery.
- Application authentication and authorization or other access controls for a public demonstration.
- Deployment identity, credential provisioning, and environment authorization mechanisms.
- Environment-specific frontend settings beyond the relative API routes and recovery policy for persistent environments.
