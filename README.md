# OpsForge

**Build. Ship. Operate.**

OpsForge is a portfolio project about building, delivering, and operating a small .NET and React application. It uses an incident and application health dashboard as the workload for practicing Docker, CI/CD, and production operations.

## Planned application

- Incident registry with create, read, update, and delete operations and three statuses, Open, In Progress, and Resolved.
- Application health dashboard with backend and database health checks.
- Application version and Git commit metadata, plus build and deployment information where available.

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

Phase 0, Repository Foundation, establishes the project documentation and repository conventions. The application and delivery pipeline are planned capabilities. See the [roadmap](docs/roadmap.md) and [proposed architecture](docs/architecture.md).

## License

OpsForge is released under the [MIT License](LICENSE).
