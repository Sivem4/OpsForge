# OpsForge on Azure Container Apps

Phase 10 is a manual, disposable demonstration. Live acceptance is pending. Keep the existing CI, staging and rollback paths. Use synthetic data only. Incident writes have no application authentication. An IP rule grants access to everyone behind that address.

The [Bicep design and offline checks](azure-infrastructure.md) cover the same topology. For a separately approved template trial, follow its state order instead of manually creating template-owned resources or applying the Web PATCH below. Keep all release, authorization, SQL, network verification and teardown gates in this runbook.

## 1. Check the image locally

Use PowerShell 7.5+, the pinned SDK and a local Linux amd64 Docker Engine. Run both blocks from the repository root in one session. Reserve port 18082 and the Phase 2 subnet in [development](development.md). The focused CRUD test uses disposable SQL Server via Testcontainers and requires acceptance of the [SQL Server license](https://go.microsoft.com/fwlink/?linkid=857698). Nothing here publishes images or opens an Azure endpoint.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
docker info --format '{{.OSType}} {{.Architecture}}'
dotnet restore OpsForge.slnx --locked-mode
dotnet test tests/OpsForge.Api.Tests/OpsForge.Api.Tests.csproj -c Release --no-restore -m:1 `
  --filter 'FullyQualifiedName~IncidentLocationTests|FullyQualifiedName~IncidentSqlServerTests.Crud_persists_across_hosts'
$key = [guid]::NewGuid().ToString('N')
$web = "opsforge-web:$key"
$api = "opsforge-api:$key"
docker build --platform linux/amd64 -t $web -f src/OpsForge.Web/Dockerfile src/OpsForge.Web
docker build --platform linux/amd64 -t $api -f src/OpsForge.Api/Dockerfile .
$wid = docker image inspect --format '{{.Id}}' $web
$aid = docker image inspect --format '{{.Id}}' $api
foreach ($mode in 'invalid', '') {
    $diagnostic = & {
        $PSNativeCommandUseErrorActionPreference = $false
        $output = docker run --rm --pull=never --network none -e "OPSFORGE_ROUTING_MODE=$mode" $wid nginx -t 2>&1
        if ($LASTEXITCODE -ne 1) { throw "Expected routing hook rejection for '$mode'" }
        $output -join "`n"
    }
    if (!$diagnostic.Contains('OPSFORGE_ROUTING_MODE must be compose or azure')) {
        throw "Unexpected failure for '$mode'"
    }
}
pwsh -NoProfile -File ./scripts/verification/Test-FrontendContainer.ps1 `
  -FrontendImage $web -ExpectedFrontendImageId $wid -ApiImage $api -ExpectedApiImageId $aid
```

Complete the browser prompts. Require exit 0 including `nginx -T`, UID 101, cache and header checks, Docker DNS replacement without a Web restart and cleanup. The default upstream still resolves `opsforge-api:8080` via `127.0.0.11` and forwards the incoming Host. For the Azure contract, use the same local Web image and the pinned Node build image as a mock. No ports are published.

```powershell
$node = ((Get-Content src/OpsForge.Web/Dockerfile -First 1) -split ' ')[1]
docker pull --platform linux/amd64 $node
$net = $mock = $proxy = $null
try {
    $net = docker network create --internal "opsforge-route-$key"
    $safe = @('--network', $net, '--cap-drop=ALL', '--security-opt=no-new-privileges', '--pull=never')
    $mock = docker run -d @safe --network-alias opsforge-api --user node `
      --sysctl net.ipv4.ip_unprivileged_port_start=0 $node sleep 180
    $proxy = docker run -d @safe --network-alias web -e OPSFORGE_ROUTING_MODE=azure $wid
    Get-Content -Raw scripts/verification/test-azure-routing.mjs |
      docker exec -i $mock node --input-type=module -
    if ((docker exec $proxy id -u) -cne '101' -or
        (docker exec $proxy readlink /tmp/opsforge-routing.conf) -cne '/etc/nginx/opsforge/routing-azure.conf') {
        throw 'Unexpected Azure UID or startup hook selection'
    }
    $effective = (docker exec $proxy nginx -T) -join "`n"
    if (!$effective.Contains('server opsforge-api:80;') -or !$effective.Contains('default opsforge-api;') -or
        $effective.Contains('127.0.0.11')) { throw 'Unexpected Azure routing' }
} finally {
    try { if ($proxy) { docker rm -f $proxy } }
    finally {
        try { if ($mock) { docker rm -f $mock } }
        finally { if ($net) { docker network rm $net } }
    }
}
```

Require three passing backend cases, the mock pass message, successful configuration checks and cleanup without errors. The MVC tests check the raw Location, the SQL test reads back the incident and the mock checks POST and GET through Nginx. Azure DNS, ingress and SQL still need live checks. The inherited entrypoint runs the LF-only executable hook as UID 101. It links one packaged configuration in writable `/tmp`. An unset mode selects `compose`. Explicitly empty or unknown values fail startup. Neither mode edits the React bundle.

## 2. Select one release after owner review and merge

The [historical run](https://github.com/Sivem4/OpsForge/actions/runs/48845369298) predates Azure routing. Select the **new** successful trusted main push containing the change. Record the full merge SHA, run ID, attempt and exact manifest artifact ID from its publication job. Also retain the matching `opsforge-release-security-<run>-<attempt>` ID. Stop on any mismatch, missing evidence, expired artifact or failed verification. Never reconstruct a manifest from tags.

Use a clean trusted checkout, GitHub CLI, and a short-lived read-only `GH_TOKEN` supplied by the owner's credential manager for metadata, artifact and attestation access. Use an empty Docker credential directory for anonymous GHCR pulls. Run in a fresh PowerShell session with an empty private scratch directory as `$work`. Replace placeholders before running.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = 'Sivem4/OpsForge'
$run = '<run-id>'
$attempt = '<attempt>'
$id = '<manifest-artifact-id>'
$expected = '<full-reviewed-main-sha>'
$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$env:DOCKER_CONFIG = (New-Item -ItemType Directory -Path "$work/docker" -Force).FullName
$repoId = gh api "repos/$repo" --jq .id
$sha = ./scripts/deployment/Confirm-PublishedRelease.ps1 -Repository $repo -RepositoryId $repoId `
  -RunId $run -Attempt $attempt -ArtifactId $id -RequireStagingVerification
if ($sha -cne $expected) { throw 'Unexpected source' }
$path = "repos/$repo/actions/artifacts/$id"
$hash = gh api $path --jq .digest
gh api "$path/zip" > "$work/release.zip"
if ("sha256:$((Get-FileHash "$work/release.zip").Hash)" -ne $hash) { throw 'Archive mismatch' }
Expand-Archive "$work/release.zip" "$work/release"
$file = "$work/release/release-manifest.json"
$identity = @{ Repository=$repo; ExpectedCommitSha=$sha; ExpectedRunId=$run; ExpectedRunAttempt=$attempt }
$r = ./scripts/deployment/Read-ReleaseManifest.ps1 -Path $file @identity
./scripts/security/Verify-ReleaseProvenance.ps1 -Manifest $file @identity
foreach ($image in $r.Images.Values) { docker pull --platform linux/amd64 $image }
$r.Images
docker run --rm --network none --entrypoint /bin/sh $r.Images.migrate -ec `
  'test -s /etc/ssl/certs/ca-certificates.crt && /opt/mssql-tools18/bin/sqlcmd -? && cat /opt/opsforge/migrations.sql'
```

Use a reachable local Linux Engine for this session. If the empty credential directory hides the Desktop context, explicitly select the verified local Engine endpoint or stop. Compare the printed SQL with section 5. Require `linux/amd64`, the exact three `ghcr.io/sivem4/opsforge-{api,web,migrate}@sha256:…` references and verified SLSA provenance and CycloneDX SBOM for each. See [release security](security.md). Use only those digests throughout, including bootstrap. Close this session after verification. Do not copy GitHub credentials into Azure.

## 3. Authorization and network

1. Obtain explicit owner authorization for cloud writes, the trial window, teardown and external Web access. The owner signs in. Require **0 PLN out of pocket**, Azure Free Trial with [spending limit](https://learn.microsoft.com/azure/cost-management-billing/manage/spending-limit) enabled, sufficient unexpired credit for all resources and cleanup margin. Check the subscription ID, credit, expiry, regional availability and estimated costs first. A budget only alerts. Skip the demo if any check fails. Never upgrade, remove the limit, buy marketplace services or enable paid log storage.
2. In the portal create one new demo-only resource group in one region. Set a teardown alarm before provisioning. Record resource IDs privately, including automatically created infrastructure groups. Use one VNet with Azure DNS and two non-overlapping subnets, e.g. `10.42.0.0/24` dedicated and delegated to `Microsoft.App/environments` and `10.42.1.0/27` undelegated for Private Link inside `10.42.0.0/16`.
3. Create a [workload profiles environment](https://learn.microsoft.com/azure/container-apps/custom-virtual-networks) using that dedicated subnet, external virtual IP, Consumption profile only, log destination None, no telemetry add-ons. Use the same environment for every app and Job. Allow required platform and GHCR egress. Keep all app ingress disabled unless specified below. Use public registry access without secrets, single revision mode and one replica (min and max 1) during checks.
4. Create an empty [Azure SQL Database](https://learn.microsoft.com/azure/azure-sql/database/free-offer) on a dedicated logical server with SQL authentication for the operator. Select General Purpose serverless, free offer and **AutoPause at free limit**. If unavailable, stop and recheck eligibility with the owner. Disable public network access from creation, including the Azure services exception. Select Proxy connection policy for TCP 1433. Approve a [private endpoint](https://learn.microsoft.com/azure/azure-sql/database/private-endpoint-overview) for `sqlServer` in the second subnet, integrate `privatelink.database.windows.net` and link the private DNS zone to the VNet. Check its A record against the endpoint NIC. Clients always use `<server>.database.windows.net` for verified TLS.

## 4. Prove the Web boundary before enabling writes

Require a stable, exclusive owner-approved IPv4 and two independent test networks. If atomic restriction, independent testing or immediate shutdown is unavailable, leave external ingress disabled. Do this before creating the API. Create `opsforge-web` from the Web digest with ingress **off**, the default mode and HTTP probes on `/index.html` port 8080. The deferred Compose resolver permits serving static files without an API. Never route demo data through this first revision.

After separate approval, use the [Container Apps update API](https://learn.microsoft.com/rest/api/resource-manager/containerapps/container-apps/update?view=rest-resource-manager-containerapps-2025-07-01) from an authenticated Azure CLI session. Confirm the subscription and copy the exact Web resource ID from Properties. Submit ingress and the single [Allow rule](https://learn.microsoft.com/azure/container-apps/ip-restrictions) together. Reject a broad CIDR, a shared exit IP or an existing external endpoint. Do not use a public-first wizard.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$webId = '<full-resource-id-of-the-demo-web-app>'
$uri = "https://management.azure.com/${webId}?api-version=2025-07-01"
$ip = [ipaddress]::Parse('<approved-ipv4>')
if ($ip.AddressFamily -ne 'InterNetwork') { throw 'Expected IPv4' }
if (az rest --method get --url $uri --query properties.configuration.ingress --output tsv) {
    throw 'Start with Web ingress disabled'
}
$body = @{
  properties = @{ configuration = @{ ingress = @{
    external = $true
    targetPort = 8080
    transport = 'auto'
    allowInsecure = $false
    ipSecurityRestrictions = @(@{ name='owner'; action='Allow'; ipAddressRange="$ip/32" })
    traffic = @(@{ latestRevision=$true; weight=100 })
  } } }
} | ConvertTo-Json -Depth 10 -Compress
$json = New-TemporaryFile
try {
    Set-Content -LiteralPath $json.FullName -Value $body -Encoding utf8
    az rest --method patch --url $uri --body "@$($json.FullName)" --output none
} finally {
    Remove-Item -LiteralPath $json.FullName
}
az rest --method get --url $uri --query properties.configuration.ingress
```

Wait for provisioning success and verify the effective rule, HTTPS, target and traffic again. Require HTTPS `/index.html` 200 from the approved network and explicit ingress denial (403) from a different public IPv4, using fresh requests without a VPN, shared proxy or cache. DNS errors and timeouts prove nothing. On any failure disable Web ingress in Networking immediately and verify closure. Recheck after switching revisions and before CRUD. No other external apps, custom domains or ports.

## 5. Bootstrap and migrate privately

Use the portal's [secret references](https://learn.microsoft.com/azure/container-apps/manage-secrets). Keep all values in the owner's password manager and secret fields. Limit secret, console, Job start and revision access to the operator. Never pass credentials as arguments, paste real values into scripts, echo environment variables, enable tracing or export raw resource definitions.

1. Create a temporary operator-only app from the migrator digest with **no ingress**, one replica, command `/bin/sh`, arguments `-c` and `exec sleep 1800`. Reference administrator username and password secrets as `SQLCMDUSER` and `SQLCMDPASSWORD`. Reference separate generated migration and API passwords as `MIG_PASS` and `APP_PASS`. Use independent 32-character random values from letters, digits, underscore and hyphen with uppercase, lowercase and digits. This allowlist keeps SQL literals and connection fields unambiguous. Set nonsecret `SQL_HOST` to the canonical hostname and `SQL_DB` to the fresh database.
2. Open the app's [portal console](https://learn.microsoft.com/azure/container-apps/container-console) with `/bin/sh`. Verify `getent ahostsv4 "$SQL_HOST"` returns the endpoint IP. Confirm the selected database and administrator privately. Run the following once in that shell. It sends SQL on stdin and suppresses sensitive bootstrap diagnostics. On failure stop, check catalog state privately and never blindly replay. Use only a new database with no existing users or objects beyond system defaults.

```sh
set +x
set -eu
for value in "$MIG_PASS" "$APP_PASS"; do
    case "$value" in *[!A-Za-z0-9_-]*) exit 1 ;; esac
    test "${#value}" -eq 32
done
test "$MIG_PASS" != "$APP_PASS"
admin() {
    /opt/mssql-tools18/bin/sqlcmd -S "tcp:$SQL_HOST,1433" -d "$SQL_DB" -N -x -b -l 30 -t 90
}
admin <<'SQL'
SELECT DB_NAME(), USER_NAME();
GO
SQL
```

After checking identity, in the same shell provision two [contained users](https://learn.microsoft.com/sql/t-sql/statements/create-user-transact-sql). Pre-create only the exact empty history table from the first EF guard so history permissions can be object-scoped.

```sh
admin >/dev/null 2>&1 <<SQL || { echo 'Bootstrap failed. Inspect privately.' >&2; exit 1; }
SET XACT_ABORT ON;
BEGIN TRANSACTION;
CREATE USER [of_migrate] WITH PASSWORD = '$MIG_PASS', DEFAULT_SCHEMA = [dbo];
CREATE USER [of_api] WITH PASSWORD = '$APP_PASS', DEFAULT_SCHEMA = [dbo];
CREATE TABLE dbo.__EFMigrationsHistory (
    MigrationId nvarchar(150) NOT NULL,
    ProductVersion nvarchar(32) NOT NULL,
    CONSTRAINT PK___EFMigrationsHistory PRIMARY KEY (MigrationId)
);
GRANT CONNECT TO [of_migrate], [of_api];
GRANT SELECT, INSERT ON OBJECT::dbo.__EFMigrationsHistory TO [of_migrate];
GRANT CREATE TABLE TO [of_migrate];
GRANT ALTER ON SCHEMA::dbo TO [of_migrate];
COMMIT;
GO
SQL
```

The current EF 10.0.16 script checks `OBJECT_ID` and history, creates `dbo.Incidents` with an identity, primary key, title/status/UTC/time-order checks and inserts `20261128183654_InitialCreate` inside a transaction. The unqualified names depend on default schema `dbo`. `GO` is a client separator. No database creation, server logins, `USE` or instance features occur in that script. Review the actual packaged script again if it differs. These are expected Azure SQL constructs. Permissions, TLS, execution and rerun still require live proof. Schema ALTER is powerful. Restrict its lifetime to this first run on the isolated empty database. Never grant db_owner.

3. Create a [manual Container Apps Job](https://learn.microsoft.com/azure/container-apps/jobs) from the exact migrator digest. In its [configuration](https://learn.microsoft.com/azure/templates/microsoft.app/2025-07-01/jobs), set trigger type Manual, `parallelism=1`, `replicaCompletionCount=1`, `replicaRetryLimit=0` and `replicaTimeout=240` seconds. Set only migration identity and password secret references as `SQLCMDUSER` and `SQLCMDPASSWORD`. Override the command and argument arrays as shown, substituting only the server and database names.

```json
{
  "command": ["/opt/mssql-tools18/bin/sqlcmd"],
  "args": ["-S","tcp:<server>.database.windows.net,1433","-d","<database>","-N","-b","-x","-l","30","-t","90","-i","/opt/opsforge/migrations.sql"]
}
```

[ODBC sqlcmd](https://learn.microsoft.com/sql/tools/sqlcmd/sqlcmd-utility) requires encryption with `-N` and validates certificates without `-C`. `-x` disables substitution. `-b` propagates SQL errors through the process exit code. Login and query timeouts are separate from the replica deadline. The default `/opt/opsforge/init.sh` assumes Compose DNS, sa, local login bootstrap and certificate trust. Never run it in Azure.

4. One operator holds the exclusive run window. Check Execution history for an empty active set, confirm no other starters or triggers, then Start once and record the execution ID. Parallelism applies within one execution. Require Succeeded and one successful replica. On failure, lost response or timeout, freeze promotion. Check the specific execution, active sessions, open transactions, table definition and history before deciding whether another start is safe. Do not retry an uncertain change, grant broader rights or reset data.
5. In the operator console check `dbo.Incidents` columns and constraints against the script, exactly one matching history row and no unexpected changes. Then run the following in the same shell. Reject any error. Verify grants via `sys.database_permissions` and role memberships. The migration user retains only connection and history read/insert grants for the guarded no-op rerun. The API gets no schema or history permissions. Delete the temporary operator app and its secrets before serving requests.

```sh
admin <<'SQL'
IF OBJECT_ID(N'dbo.Incidents', N'U') IS NULL OR
   (SELECT COUNT(*) FROM dbo.__EFMigrationsHistory) <> 1 OR
   NOT EXISTS (SELECT 1 FROM dbo.__EFMigrationsHistory
               WHERE MigrationId = N'20261128183654_InitialCreate' AND ProductVersion = N'10.0.16')
    THROW 51000, 'Unexpected schema or migration history', 1;
REVOKE ALTER ON SCHEMA::dbo FROM [of_migrate];
REVOKE CREATE TABLE FROM [of_migrate];
GRANT SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Incidents TO [of_api];
GO
SQL
```

## 6. Activate the application

- Create `opsforge-api` from the API digest after the grants. Set `ConnectionStrings__OpsForge` from one ACA secret built privately with canonical TCP server on 1433, database, contained API identity and password, `Encrypt=True` and `TrustServerCertificate=False`. No administrator or Job credential belongs here. Keep SQL public access disabled.
- Use [internal HTTP ingress](https://learn.microsoft.com/azure/container-apps/ingress-how-to), `external=false`, transport auto, target 8080, `allowInsecure=true` **only on API** to avoid redirecting the environment-only port 80 hop. No direct public API. The internal HTTP hop relies on the isolated environment. Do not admit unrelated workloads.
- Configure [HTTP probes](https://learn.microsoft.com/azure/container-apps/health-probes) directly on container port 8080. For Web use `/index.html` for all three. For API use `/health/live` for startup and liveness and `/health/ready` for readiness. Use the following explicit settings in seconds, success threshold 1.

| Probe | Initial delay | Period | Timeout | Failure threshold |
| --- | ---: | ---: | ---: | ---: |
| Startup | 1 | 5 | 3 | 12 |
| Liveness | 5 | 10 | 3 | 3 |
| Readiness | 2 | 10 | 5 | 3 |

- Require a ready API replica. Update Web to the same digest with `OPSFORGE_ROUTING_MODE=azure`. The [environment DNS](https://learn.microsoft.com/azure/container-apps/connect-apps) resolves `opsforge-api` at Nginx start. Web sends HTTP to `opsforge-api:80` with `Host: opsforge-api`. Ingress forwards to the active API revision on 8080. Restart the Web revision after an environment DNS address change. Browser calls remain relative. Leave the packaged entrypoint and command intact for both apps.
- Confirm the /32 rule is intact. For each app check Revisions and replicas, active revision, effective digest, one ready replica, 100% traffic to the intended revision and no old active revision. Check the Job execution image too. Repeat both network tests for `/` and `/api/version` before writing. Disable ingress immediately if any check fails.

## 7. Record results and tear down

1. On the allowed network use browser Network tools on the HTTPS Web origin. Require the dashboard and assets, `GET /health/live` and `GET /health/ready` returning 200 with `{"status":"healthy"}`, and `GET /api/version` 200 with `version`, `commitSha` and `buildTimestampUtc` matching the manifest exactly.
2. Create a synthetic incident (POST `/api/incidents` 201). Require exactly one `Location` equal to `/api/incidents/<id>` using the ID from the JSON body. Resolve it against the original HTTPS Web URL and GET that URI without redirects. Require the same origin, 200 and the same incident. Edit and move to `inProgress` (PUT 200), then GET again. Save the synthetic fields, ID and both timestamps. Pause writes. Repeat the exclusive Job procedure once with the same digest and database. Require success, then identical GET data and list membership. Delete through Web (204), verify GET 404 and refresh the list.
3. For image pull failures check digest, public visibility, architecture and egress. For Web startup or gateway failures check the API name, environment, internal ingress, HTTP redirect settings and ready replicas. Check probe path, port and timing before changing anything. SQL resume can outlast the readiness budget. Check private DNS, TLS and database status, allow a bounded two-minute observation after resume and stop if unhealthy. Liveness stays SQL-independent. Application readiness 503 with unhealthy JSON differs from a platform gateway response with no ready replica. Never retry a write with unknown outcome.
4. Save only redacted release identity, all three effective digests, execution IDs and outcomes, revision names, readiness and traffic, two-network results, endpoint statuses and metadata, synthetic data comparison and teardown evidence. Exclude credentials, environment dumps, raw request logs, IPs and connection details.
5. **Always clean up, including on failure.** Disable Web ingress, verify loss of access and stop any active demo execution. Confirm the subscription, dedicated resource group ID, inventory and deletion authorization before deleting that group in the portal. Do not touch shared resources. Confirm the group is gone and search All resources and Resource groups for the recorded managed infrastructure, load balancers, public IPs, endpoint NIC, private endpoint, DNS zone and VNet links. Verify removal and revisit Cost Analysis after charges settle. Escalate orphaned resources to the owner. Never delete an unidentified managed group. [Network resources](https://azure.microsoft.com/pricing/details/private-link/) and [associated infrastructure](https://learn.microsoft.com/azure/container-apps/billing) can still cost credit at zero replicas.

Live acceptance requires all checks including cleanup. Persistent staging, cloud automation and paid logging are excluded. Bicep follows in Phase 11 and portfolio evidence in Phase 12. Hosted rollback and reassessment exercises remain separate.
