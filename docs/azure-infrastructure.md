# Azure infrastructure with Bicep

This is an offline design for the [disposable Container Apps trial](azure-deployment.md). No Azure deployment is authorized or verified. Keep the runbook open for the security, data, evidence and teardown gates. Use Bicep in place of the corresponding portal creation steps and Web PATCH, never both writers for the same setting.

## Local review

Run from the repository root in PowerShell 7.5+. No account or SDK login is needed.

```powershell
pwsh -NoProfile -File ./infra/azure/verify.ps1
```

This checks source patterns and negative fixtures only. For the compiler path, the following optional **owner-only** procedure downloads the [official Windows x64 release](https://github.com/Azure/bicep/releases/tag/v0.39.26) outside Git after tool approval. Its SHA-256 pin comes from the GitHub release asset metadata. Use a temporary directory outside the checkout. No PATH or policy changes are needed.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$tools = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "opsforge-cli-$([guid]::NewGuid().ToString('N'))")
$exe = Join-Path $tools.FullName 'bicep.exe'
$uri = 'https://github.com/Azure/bicep/releases/download/v0.39.26/bicep-win-x64.exe'
$sha256 = 'c8987f2e7a55012f52111124e494963e71815961a7f7a3a7767e188dfba7d74b'
Invoke-WebRequest -Uri $uri -OutFile $exe -TimeoutSec 120
if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $sha256) {
    throw 'Unexpected Bicep binary. Do not execute it.'
}
$version = & $exe --version
if ($version -notmatch '\b0\.39\.26\b') { throw 'Unexpected compiler version' }
pwsh -NoProfile -File ./infra/azure/verify.ps1 -Compiler $exe
```

The [verifier](../infra/azure/verify.ps1) runs standalone [lint, build and build-params](https://learn.microsoft.com/azure/azure-resource-manager/bicep/bicep-cli) with local modules and `--no-restore`. It checks generated Azure Resource Manager (ARM) JSON, including secure input types, then requires parameter compilation to reject `unsupported-state`. The Web check follows the nested deployment into the app, matches the expected authorization expression and inspects a literal HTTPS ingress object with one owner /32 rule. Changes to source formatting or compiler expression serialization can require review. Neither check evaluates arbitrary ARM expressions or proves provider enforcement. Review all warnings. In the printed temporary directory inspect nested templates for the conditions, image expressions, network IDs, probes, Job settings and absence of sensitive outputs. Never use real values, upload compiled artifacts or commit them. The example uses dummy digests, an empty credentials object and the disabled trial default. It is intentionally unsuitable for deployment.

Local verification passed with standalone Bicep 0.39.26 and zero warnings. Lint, template and example compilation, generated ARM checks and rejection of the invalid state (BCP033) passed. Provider validation, repeat deployment and live Azure acceptance remain pending.

Compiler success cannot confirm provider behavior, eligibility, execution of runtime `fail()` guards, DNS, access rules, readiness, costs or repeatability. Cloud validation and what-if are outside this scope.

## Resource ownership and prerequisites

Bicep declares the desired properties of resources. [main.bicep](../infra/azure/main.bicep) targets an **existing empty dedicated resource group** in its own region. Keep that group, region and one verified release fixed for the trial. SQL uses `opsforge-` plus `uniqueString(resourceGroup().id)` and database `OpsForgeDemo`. Other names are fixed in the dedicated scope. Stop on collisions. The root outputs only the expected SQL hostname and environment name.

- Recheck [trial and network prerequisites](azure-deployment.md#3-authorization-and-network) before any future operation. Require express owner approval, Free Trial, active spending limit, enough unexpired credit and cleanup time, and zero out-of-pocket cost. `confirmTrial` defaults to false. It records an operator acknowledgement, not an eligibility check. A budget sends alerts only.
- Verify [free database availability](https://learn.microsoft.com/azure/azure-sql/database/free-offer) in the group region first. The [SQL schema](https://learn.microsoft.com/azure/templates/microsoft.sql/2023-08-01/servers/databases) supports General Purpose serverless, `useFreeLimit: true` and `freeLimitExhaustionBehavior: 'AutoPause'`. Exhaustion can suspend access until next month. This differs from idle auto-pause. Stop on rejection or unexpected billing settings. Never retry with paid overage. Replicas, the Job, networking, DNS, private endpoints, public IPs and transfer may consume credit even when the database is free. Network charges can persist at zero replicas.
- Follow [release selection](azure-deployment.md#2-select-one-release-after-owner-review-and-merge). Confirm-PublishedRelease requires the trusted repository, main push, run, attempt, artifact and staging evidence. Check the original ZIP digest. Read-ReleaseManifest validates the source SHA, run identity, linux/amd64 and roles. Verify-ReleaseProvenance checks provenance and SBOM for each digest. Use only the three resulting anonymous GHCR references in `images.api`, `images.web` and `images.migrate`. The entry template checks repository names and lowercase SHA-256 shape at evaluation. Syntax cannot prove a common release or image availability. Never deploy a child module directly.
- `credentials` is a required [secure object](https://learn.microsoft.com/azure/azure-resource-manager/bicep/parameters). Supply only the fields below using protected in-memory input. Each receiving module requires individual secure strings without defaults. ARM suppresses secure parameter values in deployment history. Plaintext parameter files, shell arguments, debug logs and generated parameter JSON do **not** inherit that protection. ACA stores app-scoped secrets and exposes them through `secretRef` to the intended container. Restrict resource and console access. Administrator names may be visible as SQL resource metadata. No secret is an output.

## Supported transitions

The required `state` selects one operation in a single design. Advance only in the order below. Use incremental mode and a single operator. Never overlap operations. The template cannot read a previous approval, infer the current state or enforce the history of transitions.

| State | Prerequisite and effect | Reapplication |
| --- | --- | --- |
| `closed` | New group only. Supply `adminLogin` and `adminPassword`. Creates network, environment, SQL, Private Link and one Web replica without ingress. Compose routing can serve static content before API DNS exists. | Only reconcile an inspected incomplete initial setup before opening Web. Reapplying later could reset routing, close ingress, modify subnets or reapply administrator credentials. |
| `restricted` | Verify SQL public access is disabled, Proxy connectivity, free settings, approved private endpoint and linked DNS. With separate exposure approval update only Web, still in Compose mode. Supply an empty credentials object. | Only before API activation. Repeating after activation would revert routing. Require both network tests again. |
| `migrate` | After the boundary tests and private operator bootstrap, supply `migrationUser` and `migrationPassword`. Define the manual Job only. | Updating its definition never launches a migration. Check for running executions first. Never automatically repeat a failed or uncertain run. |
| `api` | Require successful migration, schema inspection, revoked DDL, verified CRUD grants and removal of the temporary operator app. Supply only `apiConnection`. Create or reconcile the internal API. | Leaves Web untouched. Confirm the same release, credentials, revision, probes and readiness again. |
| `active` | Only after a ready API replica. Update Web alone with Azure routing and exactly the same approved rule. Supply an empty credentials object. | Reasserts the restricted Web configuration. Never reuse this operation to reopen an emergency shutdown. Reauthorize and retest any drift before proceeding. |

For both Web exposure operations set `authorizeRestrictedWeb` explicitly and supply `ownerIPv4` as four integers from 0 to 255. Require an exclusive stable public address, confirmed privately. The [Web module](../infra/azure/modules/web.bicep) submits HTTPS and exactly one [Allow rule](https://learn.microsoft.com/azure/container-apps/ip-restrictions) together, with a fixed /32 suffix. Never enable public access first. Confirm the effective address, HTTPS and 100% traffic to the intended single revision. Require 200 from the approved network and 403 from a separate network **before API activation** and again after switching Web. On ambiguity disable ingress immediately, verify closure and stop. If these conditions cannot be guaranteed, remain closed.

Module outputs establish creation dependencies. The [delegated subnet](https://learn.microsoft.com/azure/container-apps/custom-virtual-networks) feeds the [Consumption environment](https://learn.microsoft.com/azure/templates/microsoft.app/2025-07-01/managedenvironments). The other subnet and SQL server feed the endpoint, its [DNS group](https://learn.microsoft.com/azure/templates/microsoft.network/2024-05-01/privateendpoints/privatednszonegroups) and VNet link. Check actual DNS resolution from the temporary operator app. The migration host, SQL FQDN output and private DNS zone derive their suffix from `az.environment().suffixes.sqlServerHostname`. The namespace distinguishes the function from the `environment` module. In Azure public cloud the server suffix is `.database.windows.net` and the zone is `privatelink.database.windows.net`. Use the canonical SQL FQDN with verified TLS, including in the API secret with the restricted contained user. Never use a private IP as the SQL server name.

Follow [bootstrap and migration](azure-deployment.md#5-bootstrap-and-migrate-privately) manually. The temporary no-ingress operator app is never template-owned. Check schema and permissions and run the [manual Job](https://learn.microsoft.com/azure/templates/microsoft.app/2025-07-01/jobs) exclusively. It overrides the Compose entrypoint with sqlcmd and the packaged script, one completion, one replica, 240 seconds and no retry. Inspect results before granting API access. Recheck grants and revision health after any secret rotation.

React calls Web on its own origin. Nginx sends Host `opsforge-api` to internal HTTP ingress on port 80. The [API app](https://learn.microsoft.com/azure/templates/microsoft.app/2025-07-01/containerapps) listens on 8080. Only its internal hop allows HTTP. Startup and liveness are independent of SQL, readiness checks SQL. Web probes use the static index. Both apps use a single replica. Finish the [smoke and teardown procedure](azure-deployment.md#7-record-results-and-tear-down), including Location, CRUD, a separately controlled migration rerun with data preservation and verification of managed resource removal.

## Manual credential rotation

An [ACA secret change](https://learn.microsoft.com/azure/container-apps/manage-secrets) is application-scoped. It creates no revision and does not refresh an existing process's environment. Reapplying `api` with only a changed secret can leave the old connection pool serving requests.

1. Schedule an authorized maintenance window. Pause writes, preserve the Web restriction and check that no migration is running. Where supported, prepare a replacement SQL principal with the same restricted grants and keep the previous one temporarily valid. A single password reset may immediately break new connections. Plan downtime and a tested recovery path in that case.
2. Update the protected input and its ACA secret together. Keep the API's `sql-connection` reference and verified TLS. Never put values in command lines, parameters on disk or evidence. Restart the affected revision or deploy a new revision with the approved digest. Expect interruption with one replica. For Job credentials, update the idle definition before the next separately authorized execution. Never start a migration just to test rotation.
3. Confirm the intended replica is serving traffic. Check liveness, readiness, a fresh SQL connection under the expected identity and permitted incident operations through restricted Web. Verify grants and both network tests. A healthy old process alone proves nothing about the new credentials.
4. On failure keep writes stopped, close ingress if access is uncertain and inspect sanitized diagnostics. Restore the previous protected input and refresh the revision only if the previous credential still works and is safe. Otherwise require operator recovery. Repeat verification before resuming.
5. After success retire old consumers, revoke superseded credentials where supported and verify readiness and SQL access again. Remove obsolete ACA secrets only after no revision or Job references them. Preserve the runbook's prompt migration privilege revocation.

## Drift and partial failure

Provisioning defines resources. Deploying a working application additionally requires the verified images, operator actions and runtime checks. Reapplying the same inputs aims to converge on the same settings. It cannot guarantee idempotency of SQL operations, unchanged data or a successful release. [Incremental deployment](https://learn.microsoft.com/azure/azure-resource-manager/templates/deployment-modes) leaves omitted resources in place but can reset unspecified properties on resources it updates.

Before any reapplication compare the actual inventory, digests, routing, restrictions, active revisions, secret versions and migration evidence with the approved state. Manual edits are configuration drift. Stop on differences, reconcile the source of truth and obtain fresh approval. A partial failure can leave live or chargeable resources. Never assume rollback or infer deletion from omission. Disable exposure first when uncertain and use the explicit owner cleanup procedure.
