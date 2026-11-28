# OpsForge architecture proposal

Phase 0 supplies repository documentation and conventions. The application, container topology, and delivery pipeline below are proposed future work. See the [roadmap](roadmap.md) for delivery and verification milestones.

## Approved principles

- Keep the incident and health dashboard small and use a single application stack.
- Build each application image once per release and promote those same image digests from staging to production after verification and authorization.
- Establish security and recovery controls when each phase introduces the relevant risk.

## Proposed application architecture

Nginx serves the built React frontend and can route API requests to ASP.NET Core. Docker Compose runs the local stack over internal networks. The backend reaches SQL Server on the database network, and a named volume persists local database data across container replacement. The frontend entry point is the intended host-facing port.

```mermaid
flowchart TD
    Browser["User browser"]
    subgraph Compose ["Local Docker Compose"]
        Web["Nginx and React frontend"]
        API["ASP.NET Core API"]
        Database["SQL Server"]
        Volume["Named database volume"]
        Web -->|"Application network"| API
        API -->|"Database network"| Database
        Database --- Volume
    end
    Browser --> Web
```

## Proposed delivery lifecycle

GitHub Actions verifies the change, then builds the application images. Images that pass the publication scan are stored in GitHub Container Registry (GHCR) and identified by digest. An authorized deployment uses those digests on staging. Production promotion depends on successful verification and its own authorization. Azure Container Apps is the future cloud target for the same delivery model.

```mermaid
flowchart TD
    Git["Git change"] --> CI["GitHub Actions verification"]
    CI --> Build["Build images once and scan"]
    Build -->|"Scan policy passes"| Registry["GHCR image digests"]
    Registry --> Staging["Authorized staging deployment"]
    Staging --> Check{"Deployment checks pass?"}
    Check -->|"Yes"| Approval["Production authorization"]
    Approval --> Production["Promote the same digests"]
    Check -->|"No"| Recovery["Stop promotion and follow recovery procedure"]
```

Build-once, deploy-many keeps the tested application artifact intact as it moves between environments. Track the originating Git commit and the digest of each image. Supply environment-specific configuration at deployment or runtime. For the frontend, a relative API path such as `/api` with Nginx reverse proxy routing is one candidate. The configuration mechanism should let environments change without unnecessarily rebuilding the frontend image.

## Public access and deployment safety

Authentication and authorization can remain deferred for local development. Before making an environment publicly accessible, select and verify an appropriate access strategy for its write operations at the API boundary. Options include authenticated and authorized writes, a read-only public demonstration, or restricting network access to the write-capable environment. Public users must never have unrestricted data-modifying access.

The first real deployment requires an approved database migration strategy, basic deployment verification, defined failure handling, and a documented recovery procedure. Assess whether the application versions involved can operate against the database schema before and after migration. Restoring an earlier application image only replaces the application artifact. Database recovery requires a separate, planned procedure when the schema or data must change.

## Deferred decisions

- Hosting for the first delivery environment and the production database strategy.
- Migration execution, sequencing, and any database recovery mechanism.
- Application authentication and authorization or other access controls for a public demonstration.
- Deployment identity, credential provisioning, and environment authorization mechanisms.
- The frontend configuration mechanism, release metadata format, and rollback implementation details.
