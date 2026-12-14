# Run the incident dashboard

Already running a disposable local stack? Start below. Otherwise use the [cold start](#cold-start) first. Use synthetic data only. The API accepts unauthenticated writes, so keep Web on loopback and never tunnel or forward the port.

## Five-minute walkthrough

Use the approved local demo instance. The examples assume the default port. If you changed it, use the actual Web binding throughout. Do not start a second stack or stop someone else's project.

### Minute 1 · Identify the running build

Open [OpsForge](http://127.0.0.1:8080) and compare the dashboard with these read-only requests in PowerShell 7.5+.

```powershell
$base = 'http://127.0.0.1:8080'
foreach ($path in '/health/live', '/health/ready', '/api/version') {
    $response = Invoke-WebRequest -Uri "$base$path" -TimeoutSec 15 -SkipHttpErrorCheck
    "$path HTTP $($response.StatusCode) $($response.Content)"
}
```

Expect 200 for all three and `{"status":"healthy"}` from both health endpoints. Liveness checks the API process. Readiness reports the SQL probe. For a default local build expect version `0.1.0` with null `commitSha` and `buildTimestampUtc`. A published API should match its [release manifest](architecture.md#trace-one-release). Pause if the API or database is unavailable.

### Minutes 2–3 · Follow a write

1. Open the browser's Network panel and filter for `incidents`. Choose **Create incident**. Use a unique synthetic title such as “Demo — delayed invoice import” with a short random suffix, a fictional description and status **Open**. Select **Save incident** once.
2. Inspect `POST /api/incidents`. Expect 201, an assigned ID, UTC timestamps and a relative `Location` such as `/api/incidents/{id}` with the actual ID. Open that returned path on the same origin in a new tab. Expect 200 and the same record.
3. Choose **Edit**, change the status to **In Progress** and save. Expect `PUT /api/incidents/{id}` to return 200. Reload the page. In the Network panel, inspect the response to `GET /api/incidents` for the same ID and creation timestamp, then mark the incident **Resolved**. A browser refresh demonstrates another read. Container recreation is a separate exercise.

### Minutes 4–5 · Confirm the outcome

Choose **Delete** and cancel. Confirm the row remains. Then delete **only the record you just created** and confirm. Expect 204, followed by 404 when reopening the saved Location. **Refresh incidents** should leave that row absent.

If a confirmed save is followed by a list error, refresh the list without repeating the write. If the result is uncertain, reconcile by ID or unique title first. Reload the dashboard to refresh operational observations. A previous healthy observation can be historical.

## Cold start

This path builds locally and uses a separate Compose project named `opsforge-demo`, a Git-ignored `.env.demo` and its own named SQL volume. It does not use or replace the development `.env`. Initial downloads, builds and SQL startup are outside the five-minute walkthrough.

### Prerequisites

- Use a trusted checkout, PowerShell 7.5+, a local Linux amd64 Docker Engine 28+ with BuildKit, Compose v2 or newer and access to the build inputs. Run from the repository root in one shell.
- Review the [SQL Server Developer license](https://go.microsoft.com/fwlink/?linkid=857698) and Microsoft ODBC Driver 18 and sqlcmd package terms. The [migration build](../docker/migrations/Dockerfile) accepts client licenses during installation. Proceed only if you accept both the server and client terms for this local use.
- Reserve a free loopback port. Check that the selected Docker context and server are local and that no other operator owns this demo project. Stop on any uncertainty. Do not reuse a shared database.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
docker context show
docker version
docker compose version
docker compose ls -a
docker volume ls --filter name=opsforge-demo_sql_data
```

If the demo is already running, use the [walkthrough](#five-minute-walkthrough). If its volume exists, keep the matching credentials. Stop if that file is missing. Do not reset the volume to resolve a login error.

### Prepare private settings

Use a clean shell. Shell variables can override an env file. The block below checks for overrides and creates settings only on first use. Never paste passwords into the terminal, reports or Git. The file is plaintext and Docker administrators can inspect container environments.

```powershell
$settings = '.env.demo'
$demo = @('--project-name', 'opsforge-demo', '--env-file', $settings, '-f', 'compose.yaml')
if (Get-ChildItem Env: | Where-Object Name -Match '^OPSFORGE_(SQL_|WEB_PORT$)') {
    throw 'Use a shell without OpsForge SQL or Web port overrides.'
}
if (!(Test-Path -LiteralPath $settings)) {
    if (docker volume ls --quiet --filter name=opsforge-demo_sql_data) {
        throw 'Recover the original demo settings before continuing.'
    }
    @(
        'OPSFORGE_SQL_ACCEPT_EULA=Y'
        "OPSFORGE_SQL_SA_PASSWORD=Sa9-$([guid]::NewGuid().ToString('N'))"
        "OPSFORGE_SQL_APP_PASSWORD=Ap9-$([guid]::NewGuid().ToString('N'))"
        'OPSFORGE_WEB_PORT=8080'
    ) | Out-File -FilePath $settings -Encoding ascii -NoClobber
}
```

If necessary, edit only `OPSFORGE_WEB_PORT` privately before startup. The [configuration template](../.env.example) lists the required names. Keep the two passwords distinct. Use `config --quiet` to avoid printing resolved credentials.

### Start and check

```powershell
docker compose @demo config --quiet
docker compose @demo up -d --build
docker compose @demo ps -a
docker compose @demo logs --tail 10 migrate
docker compose @demo port web 8080
```

Check `ps -a` again as startup completes. Expect healthy SQL, `migrate` exited with code 0, healthy API and running Web. The migrator should report `OpsForgeCompose migrations and application login verification succeeded.` Only Web should have a host binding, normally `127.0.0.1:8080`. An internal container port alone is not a host binding. Check readiness separately before starting the [walkthrough](#five-minute-walkthrough).

### Troubleshooting

| Observation | Next check |
| --- | --- |
| Web serves HTML but requests fail | Web can start before API. Check SQL health, migrator exit and API status in that order. A proxy error does not establish SQL downtime. |
| Migration fails | Check license acceptance, the original settings for this volume and bounded migrator logs. Stop before retrying an uncertain migration. Do not share raw configuration. |
| Liveness 200, readiness 503 with the expected unhealthy response | The API responded but its SQL probe failed or exceeded its budget. Check SQL availability, network and login. A timeout alone does not identify a root cause. |
| Port occupied | Leave the other process alone. Choose another free demo port and use it in the browser and PowerShell. |
| No traces | The base stack does not start the optional telemetry services. An absent trace is not proof that no request reached the API. |

### Stop and retain data

Only for the demo you started, in the same shell with the same `$demo` arguments, check the project before stopping it.

```powershell
docker compose @demo ps -a
docker compose @demo down
```

This removes the project's containers and networks. Keep the named volume and matching `.env.demo` for the next run. See [Compose lifecycle](development.md#local-docker-compose-stack) for the distinction between stopping, recreating and removing resources.

## Optional isolated exercises

These are separate, explicitly authorized experiments. Review each procedure's project, credentials, port, cleanup and data boundaries first. Never point them at a shared environment or reuse the demo as a fault target.

- [SQL interruption and persistence](development.md#local-docker-compose-stack) on a dedicated test stack.
- [Deploy a published release](development.md#deploy-a-published-release) and [verify candidate success and recovery](development.md#verify-deployment-and-rollback).
- [Trace HTTP and SQL, then investigate Collector recovery](observability.md#isolated-exercises).
- [Inspect offline Bicep checks](azure-infrastructure.md#local-review). No Azure deployment is needed for this demo.
