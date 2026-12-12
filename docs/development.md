# Backend development

Phase 1A is accepted and delivers an ASP.NET Core incident API and an EF Core SQL Server migration. The repository owner verified the locked restore, solution build, all 33 database-independent tests, and the migration with the pinned EF Core CLI. The owner also migrated both LocalDB databases, passed all five SQL Server integration tests, and verified manual CRUD and persistence across an API restart. The development listener is loopback-only.

Phase 1B is accepted and adds liveness, SQL Server readiness, and build-time version metadata. See [React dashboard development](#react-dashboard-development) for the Phase 1C frontend.

## Restore, build, and test without SQL Server

Run these commands from the repository root in Windows PowerShell 5.1 or PowerShell 7. Use the SDK version in [global.json](../global.json). Restore the repository tool manifest to use the pinned EF CLI. Locked-mode restore is the standard workflow for both projects.

```powershell
dotnet --version
dotnet --list-runtimes
dotnet tool restore
dotnet ef --version
dotnet restore OpsForge.slnx --locked-mode
dotnet build OpsForge.slnx --no-restore
dotnet test OpsForge.slnx --no-build --no-restore --filter 'Category!=SqlServer'
```

For an intentional EF Core update, align the SQL Server provider, design package and local `dotnet-ef` tool. Run `dotnet restore OpsForge.slnx --force-evaluate -p:Configuration=Release` from the repository root so both projects refresh their lockfiles. Review both `packages.lock.json` diffs and the direct and transitive versions with `dotnet package list --project OpsForge.slnx --no-restore --include-transitive`. Repeat locked-mode restore, then build and test the updated solution and run the migration checks below.

EF Core `10.0.11` generated `InitialCreate`. The repository owner verified it with the `10.0.15` CLI during Phase 1. The current tool manifest pins `10.0.16`. Use these commands to check the model and generate migration SQL without connecting to a database:

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
dotnet ef migrations has-pending-model-changes --project $opsForgeApi --startup-project $opsForgeApi --no-build -- --environment Development
dotnet ef migrations script 0 InitialCreate --project $opsForgeApi --startup-project $opsForgeApi --no-build -- --environment Development
dotnet ef migrations script InitialCreate 0 --project $opsForgeApi --startup-project $opsForgeApi --no-build -- --environment Development
```

## Local SQL Server prerequisites

Use a separately authorized local SQL Server instance. The standard Windows setup uses SQL Server Express LocalDB and integrated Windows authentication. In your regular PowerShell session, inspect LocalDB with these read-only commands:

```powershell
sqllocaldb versions
sqllocaldb info
sqllocaldb info MSSQLLocalDB
```

A registry access error in a restricted tool session can occur while the same commands succeed in the Windows owner's console. If authorized to start the instance and connect, run:

```powershell
sqllocaldb start MSSQLLocalDB
sqllocaldb info MSSQLLocalDB
sqlcmd -S '(localdb)\MSSQLLocalDB' -E -C -d master -b -l 5 -Q 'SELECT 1 AS Ready;'
```

`-C` and `TrustServerCertificate=True` are for this local setup. If LocalDB is unavailable, the API can use an approved SQL Server Developer or Express connection string. The current [automated SQL tests](#run-sql-server-integration-tests) use a separate temporary container.

The app reads `ConnectionStrings:OpsForge`. The Development default targets `OpsForge_Dev`. For a local override, provide `ConnectionStrings__OpsForge` in the process environment or set the same key in ASP.NET Core User Secrets for the API project. Keep actual credentials out of source, shell transcripts, and shared output. The app opens its database connection when an operation needs it, including in Development.

## Migrate the development database

Run this separately authorized procedure from the repository root after a successful build and migration review. The EF CLI's explicit `--connection` selects the migration target even when development configuration or User Secrets refer to a different database. This example contains no credential.

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
$opsForgeDev = 'Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Dev;Integrated Security=True;Encrypt=True;TrustServerCertificate=True'
dotnet ef database update --project $opsForgeApi --startup-project $opsForgeApi --no-build --connection $opsForgeDev -- --environment Development
if ($LASTEXITCODE -ne 0) { throw 'OpsForge_Dev migration failed.' }
```

## Run SQL Server integration tests

Use an accessible Docker Engine running Linux amd64 containers and allow it to pull the Phase 3 SQL Server Developer image and the Testcontainers cleanup image. One xUnit class fixture starts SQL on a dynamically assigned port with a generated password. Each test case gets its own database with the existing EF Core migrations applied before its API host starts. Fixture disposal and the Testcontainers resource reaper remove temporary resources. The fixture takes its connection from the container, independent of application settings, LocalDB and Compose data. SQL startup has a three-minute cancellation budget and each database migration has a 45-second budget.

```powershell
dotnet test tests/OpsForge.Api.Tests/OpsForge.Api.Tests.csproj --no-build --no-restore --filter 'Category=SqlServer' --results-directory TestResults/backend --logger 'trx;LogFileName=sql-server.trx' -- RunConfiguration.TreatNoTestsAsError=true
```

Run the SQL filter after building the matching configuration. Docker and migration failures fail the SQL suite. Use `Category!=SqlServer` for a Docker-free run. The database-independent HTTP test host blocks SQL connections.

## Start and exercise the API

After migrating `OpsForge_Dev`, start the API with an explicit development target:

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
$env:ConnectionStrings__OpsForge = 'Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Dev;Integrated Security=True;Encrypt=True;TrustServerCertificate=True'
dotnet run --project $opsForgeApi --no-build --launch-profile http
```

Without the launch profile, use `dotnet run --project $opsForgeApi --no-build --no-launch-profile -- --environment Development --urls http://127.0.0.1:5080`. Keep the write-capable development host on loopback.

In another Windows PowerShell 5.1 or PowerShell 7 session, verify the listener and exercise create, read, list, and update:

```powershell
$opsForgeListener = @(Get-NetTCPConnection -State Listen -LocalPort 5080 -ErrorAction Stop)
if ($opsForgeListener.Count -ne 1 -or $opsForgeListener[0].LocalAddress -ne '127.0.0.1') {
    throw 'Expected one listener on 127.0.0.1:5080.'
}
$opsForgeBase = 'http://127.0.0.1:5080/api/incidents'
$opsForgeTitle = "Phase 1A smoke $([guid]::NewGuid())"
$opsForgeCreate = @{ title = $opsForgeTitle; description = 'Smoke test'; status = 'open' } | ConvertTo-Json
$opsForgeCreated = Invoke-WebRequest -Uri $opsForgeBase -Method Post -ContentType 'application/json' -Body $opsForgeCreate -UseBasicParsing -ErrorAction Stop
$opsForgeIncident = $opsForgeCreated.Content | ConvertFrom-Json
$opsForgeLocation = @($opsForgeCreated.Headers['Location'])
if ($opsForgeCreated.StatusCode -ne 201 -or $opsForgeLocation.Count -ne 1 -or
    $opsForgeLocation[0] -cne "/api/incidents/$($opsForgeIncident.id)") {
    throw 'Expected 201 Created and a root-relative incident Location.'
}
$opsForgeUrl = [uri]::new([uri]$opsForgeBase, [string]$opsForgeLocation[0]).AbsoluteUri
$opsForgeRead = Invoke-RestMethod -Uri $opsForgeUrl -UseBasicParsing -ErrorAction Stop
if ($opsForgeRead.id -ne $opsForgeIncident.id -or $opsForgeRead.title -cne $opsForgeTitle) {
    throw 'GET on the returned Location did not retrieve the created incident.'
}
Invoke-RestMethod -Uri $opsForgeBase -UseBasicParsing -ErrorAction Stop

$opsForgeUpdate = @{ title = $opsForgeTitle; status = 'resolved' } | ConvertTo-Json
$opsForgeUpdated = Invoke-WebRequest -Uri $opsForgeUrl -Method Put -ContentType 'application/json' -Body $opsForgeUpdate -UseBasicParsing -ErrorAction Stop
$opsForgeSaved = $opsForgeUpdated.Content | ConvertFrom-Json
if ($opsForgeUpdated.StatusCode -ne 200 -or $opsForgeSaved.status -ne 'resolved' -or
    $opsForgeSaved.createdAtUtc -ne $opsForgeIncident.createdAtUtc -or $null -ne $opsForgeSaved.description) {
    throw 'Unexpected update response.'
}
```

Stop and restart the API in the first session with the same command and development connection. Keep LocalDB running and retain the variables in the second session. Verify persistence and remove only the smoke record:

```powershell
$opsForgePersisted = Invoke-RestMethod -Uri $opsForgeUrl -UseBasicParsing -ErrorAction Stop
if ($opsForgePersisted.id -ne $opsForgeIncident.id -or $opsForgePersisted.title -ne $opsForgeTitle -or
    $opsForgePersisted.status -ne 'resolved') {
    throw 'Expected to read the same resolved incident after restarting the API.'
}
if ((Invoke-WebRequest -Uri $opsForgeUrl -Method Delete -UseBasicParsing -ErrorAction Stop).StatusCode -ne 204) {
    throw 'Expected 204 after deleting the smoke incident.'
}
try {
    $opsForgeStatus = [int](Invoke-WebRequest -Uri $opsForgeUrl -UseBasicParsing -ErrorAction Stop).StatusCode
} catch {
    $opsForgeResponse = $_.Exception.PSObject.Properties['Response']
    if ($null -eq $opsForgeResponse -or $null -eq $opsForgeResponse.Value) {
        throw
    }
    $opsForgeStatus = [int]$opsForgeResponse.Value.StatusCode
}
if ($opsForgeStatus -ne 404) {
    throw 'Expected 404 after deletion.'
}
```

Status values in JSON are `open`, `inProgress`, and `resolved`. `PUT` replaces editable fields, so omitting `description` clears it. Validation errors use Problem Details.

## Restricted agent workflow

The agent can build against the owner's restored NuGet cache. If the default build fails in a restricted session, use `dotnet build OpsForge.slnx --no-restore -m:1`. The cause of the default parallel build failure is unconfirmed. VSTest lost communication with `testhost` in the sandbox, a separate TCP loopback probe returned Winsock `10013` (`AccessDenied`), and LocalDB access was restricted.

The agent implements changes, prepares verification commands, and runs builds. The owner restores packages when feed access is restricted, runs tests and local database operations when the sandbox prevents them, and handles Git mutations. This temporary split applies to local verification.

## Phase 1A limitations

- Incident listing is unpaginated. The API is for local development and requires an access strategy before public deployment.
- Concurrent edits follow last-write-wins without a row version. `UpdatedAtUtc` is protected against clock regression relative to the entity snapshot read by each request. Concurrent requests can commit in a different order from their timestamps, so global monotonicity is not guaranteed.
- Production migration and recovery procedures are deferred. See the [roadmap](roadmap.md) and [proposed architecture](architecture.md).

## Operational endpoints

| Request | Result |
| --- | --- |
| `GET /health/live` | `200` with `{"status":"healthy"}` while the API can respond. |
| `GET /health/ready` | `200` with `{"status":"healthy"}` after connecting to the configured database and getting `1` from `SELECT 1` within the deadline. Failure, missing SQL configuration, and timeout return `503` with `{"status":"unhealthy"}`. |
| `GET /api/version` | `200` with `{"version":"0.1.0","commitSha":null,"buildTimestampUtc":null}` for a default build. |

All three responses use `application/json; charset=utf-8` and a `Cache-Control` header containing `no-store`. The routes accept GET. Liveness and version remain accessible during a database outage. An API that cannot be reached yields a transport error. Health responses contain only the public status.

`OpsForge:Health:ReadinessTimeoutSeconds` defaults to `3` and accepts integers from `1` to `10`. Set `OpsForge__Health__ReadinessTimeoutSeconds` before startup to override it. Invalid configuration fails startup with the name of the affected setting, and a change requires a restart. SQL configuration is evaluated on a readiness request. The host starts without connecting to SQL or running migrations. Connectivity does not establish schema compatibility.

The monotonic readiness deadline covers waiting for the application-wide slot, worker scheduling, opening the connection, and executing the command. The single-probe gate bounds physical SQL work. Incoming HTTP requests can wait for the slot until their own deadlines. The probe uses a separate non-pooled connection and disables reconnect attempts. Each physical probe pays the cost of a new connection. Review probe frequency and pooling during deployment reliability work.

Positive connection and command timeouts constrain their respective stages. The HTTP wait has its own overall deadline because driver cancellation is cooperative. The worker retains the gate until it disposes its SQL resources and driver cancellation callbacks finish. Readiness can return `503` while that cleanup continues. If a client cancels its request, cancellation propagates to the probe without publishing a normal readiness result.

Readiness sanitizes physical SQL exceptions to preserve the public health contract. The [observability runbook](observability.md) explains the readiness outcomes, SQL command telemetry and safe request logs. Detailed physical probe failure classification remains deferred.

## Build-time release identity

The Git commit SHA identifies a source revision. `GET /api/version` reports the running artifact's embedded version and any supplied build-time metadata. Builds from the same commit can carry different build timestamps. Runtime configuration controls settings such as the database target and readiness timeout. The artifact's embedded identity stays fixed across runtime configuration changes.

The API embeds the project's `Version` and any optional metadata in its assembly. `OpsForgeCommitSha` accepts 40 lowercase hexadecimal characters. `OpsForgeBuildTimestampUtc` accepts a valid UTC date and time in `yyyy-MM-ddTHH:mm:ssZ` form. The build rejects invalid values. A regular build leaves both optional fields null. The endpoint only reads the explicit OpsForge assembly metadata. SDK-generated informational version and source revision attributes remain separate from this contract.

Use a clean release checkout when recording provenance for a real release:

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
$opsForgeChanges = @(git --no-optional-locks status --porcelain=v1 --untracked-files=all)
if ($LASTEXITCODE -ne 0 -or $opsForgeChanges.Count -ne 0) {
    throw 'Expected a clean release checkout.'
}
$opsForgeSha = git --no-optional-locks rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Could not read the release commit.' }
$opsForgeBuildTime = [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture)
dotnet build $opsForgeApi -c Release --no-restore -m:1 "-p:OpsForgeCommitSha=$opsForgeSha" "-p:OpsForgeBuildTimestampUtc=$opsForgeBuildTime"
if ($LASTEXITCODE -ne 0) { throw 'Release build failed.' }
```

For a metadata smoke test, use synthetic values in a Release build and label it as a test artifact. Observe `/api/version` on that Release build before rebuilding. A subsequent build in the same configuration without the optional properties must return both fields to null. Finish by leaving a default build in place. The normal Debug test build is separate.

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
try {
    dotnet build $opsForgeApi -c Release --no-restore -m:1 '-p:OpsForgeCommitSha=0123456789abcdef0123456789abcdef01234567' '-p:OpsForgeBuildTimestampUtc=2026-11-30T17:00:00Z'
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic metadata build failed.' }
    # Read /api/version from a local Release host with --no-build, then stop it before continuing.
    Read-Host 'Press Enter after checking the synthetic values and stopping the Release host' | Out-Null
} finally {
    dotnet build $opsForgeApi -c Release --no-restore -m:1
    if ($LASTEXITCODE -ne 0) { throw 'Default metadata build failed.' }
}
```

For that check, start the host in a free loopback session with `dotnet run --project src/OpsForge.Api/OpsForge.Api.csproj -c Release --no-build --launch-profile http`, and read `Invoke-RestMethod -Uri 'http://127.0.0.1:5080/api/version' -UseBasicParsing -ErrorAction Stop` in a second session. Stop the host before rebuilding. Omit both metadata properties for the default build.

## Phase 1B verification

### Owner-confirmed acceptance

The owner confirmed that the targeted corrections F-01 through F-05 were applied successfully and that Phase 1B passed final code review. The Debug solution build succeeded with zero warnings and zero errors. The documentation examples passed parser verification in Windows PowerShell 5.1 and PowerShell 7.

All 69 automated tests passed, including 64 of 64 database-independent tests and 5 of 5 SQL Server integration tests.

`GET /api/version` returned the synthetic metadata from the Release build. A subsequent incremental Release build without the optional metadata properties returned `null` for both optional fields.

The dedicated LocalDB experiment confirmed that liveness remained available, readiness reported the outage, and version metadata stayed stable. The owner restored the database and verified readiness recovery on the same API process. The owner reported:

> Readiness returned 503 in 30 ms during the outage and recovered on process 12056.

The measured timing and recovery apply to this dedicated LocalDB run. Other database, network, or driver failures can behave differently.

### Repeat the automated checks

Run the following in Windows PowerShell 5.1 or PowerShell 7 outside the sandbox. The filter targets 64 database-independent cases, including the 33 cases from Phase 1A. The separate authorized SQL procedure above still targets five cases. Test counts refer to discovered cases, including theory rows.

Use the standard Debug build without metadata property overrides. The version endpoint test expects version `0.1.0` and both optional fields to be null in Debug. Use Release for synthetic metadata checks. The same test reads the raw optional assembly attributes as its independent expectations in Release and checks that runtime configuration cannot replace them.

```powershell
dotnet build OpsForge.slnx -c Debug --no-restore -m:1
if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
dotnet test OpsForge.slnx -c Debug --no-build --no-restore --filter 'Category!=SqlServer'
if ($LASTEXITCODE -ne 0) { throw 'Database-independent tests failed.' }
```

### Dedicated LocalDB failure and recovery

Run this experiment only with separate owner authorization for local `MSSQLLocalDB` and a database reserved exclusively for the experiment. Both `ALTER DATABASE SET OFFLINE` and `SET ONLINE` can invalidate the instance plan cache. Recompilation can temporarily affect queries in other databases on the same instance. The dedicated database limits the target of the state change, while plan-cache effects can cross database boundaries. The owner must ensure that no unrelated workload is actively using the instance before provisioning, running the outage, or restoring the database. Keep LocalDB running and leave `OpsForge_Dev` and `OpsForge_Phase1Tests` untouched. Avoid dashboard or concurrent polling during the exercise.

#### Provision the empty lab database

Ask the owner for explicit authorization to create `OpsForge_Phase1BReadiness` on this instance if it is absent. Run the following in an owner console only with that authorization. For an existing database, proceed only if the owner can confirm it is already reserved exclusively for this lab and it is `ONLINE`. Otherwise stop. This procedure leaves existing databases untouched.

```powershell
if ((Read-Host 'Type AUTHORIZE OpsForge_Phase1BReadiness to confirm owner authorization on MSSQLLocalDB') -cne 'AUTHORIZE OpsForge_Phase1BReadiness') {
    throw 'Provisioning was not authorized.'
}
$labInstance = '(localdb)\MSSQLLocalDB'
$inspect = @'
SET NOCOUNT ON;
IF COALESCE(CONVERT(int, SERVERPROPERTY('IsLocalDB')), 0) <> 1
BEGIN
    THROW 51000, 'Expected LocalDB.', 1;
END;
SELECT COALESCE((SELECT state_desc FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness'), N'ABSENT');
'@
$stateOutput = @(sqlcmd -S $labInstance -d master -E -C -b -l 5 -t 5 -h -1 -W -Q $inspect)
if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the LocalDB target.' }
$state = @($stateOutput | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($state.Count -ne 1) { throw 'Could not determine the unique lab database state.' }

if ($state[0] -ceq 'ABSENT') {
    $create = @'
IF COALESCE(CONVERT(int, SERVERPROPERTY('IsLocalDB')), 0) <> 1
BEGIN
    THROW 51000, 'Expected LocalDB.', 1;
END;
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness')
BEGIN
    THROW 51002, 'Database already exists. Verify its reservation before proceeding.', 1;
END;
EXEC(N'CREATE DATABASE [OpsForge_Phase1BReadiness];');
'@
    sqlcmd -S $labInstance -d master -E -C -b -l 5 -t 30 -Q $create
    if ($LASTEXITCODE -ne 0) { throw 'Dedicated database creation failed. Inspect the target before retrying.' }
} elseif ($state[0] -ceq 'ONLINE') {
    if ((Read-Host 'Type EXCLUSIVE OpsForge_Phase1BReadiness only for an existing database already reserved for this lab') -cne 'EXCLUSIVE OpsForge_Phase1BReadiness') {
        throw 'Existing database reservation could not be confirmed.'
    }
} else {
    throw "The existing database is $($state[0]). Stop and verify its reservation and state."
}

$verify = @'
IF COALESCE(CONVERT(int, SERVERPROPERTY('IsLocalDB')), 0) <> 1
BEGIN
    THROW 51000, 'Expected LocalDB.', 1;
END;
IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness' AND state_desc = N'ONLINE')
BEGIN
    THROW 51001, 'Expected OpsForge_Phase1BReadiness ONLINE.', 1;
END;
SELECT name, state_desc FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness';
'@
sqlcmd -S $labInstance -d master -E -C -b -l 5 -t 5 -Q $verify
if ($LASTEXITCODE -ne 0) { throw 'Dedicated database identity or ONLINE state verification failed.' }
```

In the first console, confirm the instance and verify that port 5080 is free. Launch this exact Debug assembly and give it the dedicated database and budget as explicit command-line settings. This connection uses Windows authentication and contains no credentials.

```powershell
sqllocaldb info MSSQLLocalDB
if ($LASTEXITCODE -ne 0) { throw 'Could not inspect MSSQLLocalDB.' }
if (@(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object LocalPort -eq 5080).Count -gt 0) {
    throw 'Port 5080 already has a listener. Stop here and identify it.'
}
$labDir = (Resolve-Path 'src/OpsForge.Api').Path
$labDll = (Resolve-Path 'src/OpsForge.Api/bin/Debug/net10.0/OpsForge.Api.dll').Path
$labConnection = 'Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1BReadiness;Integrated Security=True;Encrypt=True;TrustServerCertificate=True'
dotnet $labDll --environment Development --contentRoot $labDir --urls http://127.0.0.1:5080 "--ConnectionStrings:OpsForge=$labConnection" '--OpsForge:Health:ReadinessTimeoutSeconds=3'
```

In the second console at the repository root, verify the process and its launch arguments before changing the database state. Read the database identity and state from that exact LocalDB instance. Enter the database name at the ownership prompt only if it is exclusively reserved for this exercise.

```powershell
$labDll = (Resolve-Path 'src/OpsForge.Api/bin/Debug/net10.0/OpsForge.Api.dll').Path
$labConnection = 'Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1BReadiness;Integrated Security=True;Encrypt=True;TrustServerCertificate=True'
$labDb = 'OpsForge_Phase1BReadiness'

function Get-OpsForgeLabListener {
    $listeners = @(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object LocalPort -eq 5080)
    if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1') {
        throw 'Expected one listener at 127.0.0.1:5080.'
    }
    return $listeners[0]
}

function Invoke-OpsForgeLabSql([string]$Sql) {
    sqlcmd -S '(localdb)\MSSQLLocalDB' -d master -E -C -b -l 5 -t 5 -Q $Sql
    if ($LASTEXITCODE -ne 0) { throw 'LocalDB lab command failed.' }
}

function Get-OpsForgeLabStatus([string]$Path, [int]$TimeoutSeconds = 8) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        $result = Invoke-WebRequest -Uri "http://127.0.0.1:5080$Path" -UseBasicParsing -TimeoutSec $TimeoutSeconds -ErrorAction Stop
        $status = [int]$result.StatusCode
    } catch {
        $response = $_.Exception.PSObject.Properties['Response']
        if ($null -eq $response -or $null -eq $response.Value) { throw }
        $status = [int]$response.Value.StatusCode
    }
    [pscustomobject]@{ Status = $status; Milliseconds = $timer.ElapsedMilliseconds }
}

$labPid = (Get-OpsForgeLabListener).OwningProcess
$labProcess = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $labPid" -ErrorAction Stop
$labArgs = $labProcess.CommandLine
if ($labProcess.Name -ne 'dotnet.exe' -or !$labArgs -or !$labArgs.Contains($labDll) -or
    !$labArgs.Contains("--ConnectionStrings:OpsForge=$labConnection") -or
    !$labArgs.Contains('--OpsForge:Health:ReadinessTimeoutSeconds=3')) {
    throw 'The listener is not the dedicated API process.'
}
$labStarted = (Get-Process -Id $labPid -ErrorAction Stop).StartTime
$labGuard = "IF COALESCE(CONVERT(int, SERVERPROPERTY('IsLocalDB')), 0) <> 1 BEGIN THROW 51000, 'Expected LocalDB.', 1; END; "
Invoke-OpsForgeLabSql ($labGuard + "IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = N'$labDb' AND state_desc = N'ONLINE') BEGIN THROW 51001, 'Expected dedicated database ONLINE.', 1; END; SELECT name, state_desc FROM sys.databases WHERE name = N'$labDb';")
if ((Read-Host 'Confirm exclusive lab use and no unrelated workload on MSSQLLocalDB by typing OpsForge_Phase1BReadiness') -cne $labDb) {
    throw 'The dedicated database or idle unrelated workload was not confirmed.'
}

if ((Get-OpsForgeLabStatus '/health/live').Status -ne 200 -or (Get-OpsForgeLabStatus '/health/ready').Status -ne 200) {
    throw 'Expected liveness and readiness before the outage.'
}
$versionUrl = 'http://127.0.0.1:5080/api/version'
$before = Invoke-WebRequest -Uri $versionUrl -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop
if ($before.StatusCode -ne 200) { throw 'Expected version before the outage.' }

try {
    Invoke-OpsForgeLabSql ($labGuard + 'ALTER DATABASE [OpsForge_Phase1BReadiness] SET OFFLINE WITH NO_WAIT;')
    if ((Get-OpsForgeLabStatus '/health/live').Status -ne 200) { throw 'Liveness failed during the outage.' }
    $unavailable = Get-OpsForgeLabStatus '/health/ready'
    if ($unavailable.Status -ne 503 -or $unavailable.Milliseconds -gt 4000) {
        throw "Expected 503 within 4000 ms. Got $($unavailable.Status) in $($unavailable.Milliseconds) ms."
    }
    $during = Invoke-WebRequest -Uri $versionUrl -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop
    if ($during.StatusCode -ne 200 -or $during.Content -cne $before.Content) {
        throw 'Version changed during the outage.'
    }
} finally {
    Invoke-OpsForgeLabSql ($labGuard + "IF EXISTS (SELECT 1 FROM sys.databases WHERE name = N'$labDb' AND state_desc = N'OFFLINE') ALTER DATABASE [OpsForge_Phase1BReadiness] SET ONLINE; IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = N'$labDb' AND state_desc = N'ONLINE') BEGIN THROW 51001, 'Expected dedicated database ONLINE after restoration.', 1; END; SELECT name, state_desc FROM sys.databases WHERE name = N'$labDb';")
}

# Use the same deadline mechanism for the complete HTTP response in both shells.
$timer = [Diagnostics.Stopwatch]::StartNew()
Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$handler.AllowAutoRedirect = $false
$client = [System.Net.Http.HttpClient]::new($handler)
$client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
$recoveryWindowMs = 15000
$attemptTimeoutMs = 4000
$recovered = $false
try {
    while ($recoveryWindowMs - $timer.ElapsedMilliseconds -ge $attemptTimeoutMs) {
        $attempt = [System.Threading.CancellationTokenSource]::new()
        $response = $null
        try {
            if ($recoveryWindowMs - $timer.ElapsedMilliseconds -lt $attemptTimeoutMs) { break }
            $attempt.CancelAfter($attemptTimeoutMs)
            $response = $client.GetAsync('http://127.0.0.1:5080/health/ready',
                [System.Net.Http.HttpCompletionOption]::ResponseContentRead, $attempt.Token).GetAwaiter().GetResult()
            $status = [int]$response.StatusCode
            $observedAtMs = $timer.ElapsedMilliseconds
        } catch {
            $failure = $_.Exception
            while ($null -ne $failure -and $failure -isnot [OperationCanceledException] -and
                -not ($failure -is [Net.WebException] -and $failure.Status -eq [Net.WebExceptionStatus]::RequestCanceled)) {
                $failure = $failure.InnerException
            }
            if (!$attempt.IsCancellationRequested -or $null -eq $failure) { throw }
            Write-Warning 'Recovery probe hit the client deadline without an HTTP response.'
            $status = $null
        } finally {
            if ($null -ne $response) { $response.Dispose() }
            $attempt.Dispose()
        }

        if ($status -eq 200 -and $observedAtMs -le $recoveryWindowMs) {
            $recovered = $true
            break
        }
        if ($null -ne $status -and $status -notin 200, 503) {
            throw "Unexpected HTTP status during recovery: $status."
        }
        if ($recoveryWindowMs - $timer.ElapsedMilliseconds -lt ($attemptTimeoutMs + 200)) { break }
        Start-Sleep -Milliseconds 200
    }
} finally {
    $client.Dispose()
}
if (!$recovered -or (Get-OpsForgeLabListener).OwningProcess -ne $labPid -or
    (Get-Process -Id $labPid -ErrorAction Stop).StartTime -ne $labStarted) {
    throw 'Expected readiness recovery within 15 seconds on the same API process.'
}
"Readiness returned 503 in $($unavailable.Milliseconds) ms during the outage and recovered on process $labPid."
```

If automatic restoration fails or the script is interrupted, use this owner-authorized manual recovery command. Confirm the database is reserved exclusively for the lab and unrelated workloads are idle before running it:

```powershell
if ((Read-Host 'Confirm exclusive lab use and no unrelated workload by typing RECOVER OpsForge_Phase1BReadiness') -cne 'RECOVER OpsForge_Phase1BReadiness') {
    throw 'Manual recovery was not confirmed.'
}
sqlcmd -S '(localdb)\MSSQLLocalDB' -d master -E -C -b -l 5 -t 5 -Q "IF COALESCE(CONVERT(int, SERVERPROPERTY('IsLocalDB')), 0) <> 1 BEGIN THROW 51000, 'Expected LocalDB.', 1; END; IF EXISTS (SELECT 1 FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness' AND state_desc = N'OFFLINE') ALTER DATABASE [OpsForge_Phase1BReadiness] SET ONLINE; IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness' AND state_desc = N'ONLINE') BEGIN THROW 51001, 'Expected dedicated database ONLINE after manual restoration.', 1; END; SELECT name, state_desc FROM sys.databases WHERE name = N'OpsForge_Phase1BReadiness';"
if ($LASTEXITCODE -ne 0) { throw 'Manual ONLINE recovery failed.' }
```

Both restoration paths verify and report the dedicated database as `ONLINE`. If `OFFLINE WITH NO_WAIT` fails, inspect the dedicated database state and keep the instance and other databases running. The 4-second outage threshold includes a 1-second local tolerance. Recovery polling starts after database restoration is verified. A poll starts only when at least 4 seconds remain in the 15-second window, so the client deadline always covers the 3-second readiness budget plus local tolerance. A real `503` and a client deadline without an HTTP response are transient outcomes for this exercise. Other HTTP statuses and transport failures stop the procedure. Recovery requires an actual `200` observed within the window on the same listener PID and process start time. Polling is confined to the manual exercise.

## React dashboard development

Use Node.js `24.18.0` and npm `11.16.0`, as pinned in `src/OpsForge.Web/.nvmrc` and enforced by the package's `devEngines`. The commands below use the Windows npm launcher. See the [Phase 1C acceptance record](#phase-1c-acceptance) for the accepted results.

From the repository root, install from the checked-in dependency manifest and lockfile, then run the frontend checks:

```powershell
Set-Location src/OpsForge.Web
node.exe --version
npm.cmd --version
npm.cmd ci
npm.cmd ls --all
npm.cmd run typecheck
npm.cmd run lint
npm.cmd test
npm.cmd run build
```

The tests use Vitest, jsdom, and controlled fetch doubles. They exercise the browser-facing behavior without starting a backend or connecting to SQL Server. Use project-local `npm.cmd install` only when intentionally regenerating the lockfile after an approved dependency change. Review the dependency graph and lockfile together. The standard installation remains `npm.cmd ci`.

Use two terminals for a local session. In the first, start the existing API against the prepared `OpsForge_Dev` database as shown in [Start and exercise the API](#start-and-exercise-the-api). In the second, run the following from the repository root:

```powershell
Set-Location src/OpsForge.Web
npm.cmd run dev
```

Open `http://127.0.0.1:5173`. Both development listeners use loopback. Vite forwards the browser's relative `/api` and `/health` paths unchanged to `http://127.0.0.1:5080`. It exits if port 5173 is occupied. The production frontend build writes static assets to `dist`. Future same-origin hosting will serve those assets and route `/api` and `/health` to the backend without rebuilding the frontend. The local Vite proxy is separate from that hosting configuration.

### Dashboard behavior

- Liveness, SQL readiness, and API artifact identity are observed independently on the first load and on manual refresh. Each observed result carries its time. When a refresh fails, the current result is unknown and the previous result is labeled historical.
- Readiness `503` with the API's unhealthy JSON is a valid SQL readiness result. Timeouts, proxy errors, and malformed responses leave the result unknown. Readiness measures database connectivity. The identity panel shows the backend artifact's version, commit SHA, and build timestamp. A null SHA or timestamp displays as `Not provided`.
- A confirmed create, update, or delete keeps its success message even if refreshing the list fails. The last loaded list is labeled potentially out of date. Use **Refresh incidents** to recover the view.
- A timeout, transport failure, or other ambiguous response may follow a committed write. The dashboard reports that uncertainty and requests the list again. Check the refreshed list before deciding whether another write is necessary. A browser cancellation does not guarantee rollback.

### Phase 1C acceptance

- Targeted corrections F-01 through F-03 were accepted after final code review. Each of the three new regression tests reproduced its defect before the implementation correction.
- All 28 frontend automated tests passed. Typecheck passed, ESLint passed with zero warnings, and the production frontend build passed.
- The production bundle uses relative API routes and contains no hardcoded development API upstream. All three dependency lockfiles stayed unchanged during the targeted corrections.
- Phase 1 has 97 accepted automated test cases across separate verification runs. The owner passed all 69 backend cases during Phase 1B verification, and all 28 frontend cases passed during Phase 1C verification.

#### Owner-confirmed browser smoke test

The owner reported:

> Phase 1C browser smoke test PASS. Wszystkie 13 punktów zaliczone.

1. The dashboard loaded successfully.
2. API liveness was healthy.
3. SQL readiness was healthy.
4. The dashboard displayed the API version and optional metadata correctly.
5. The owner created an incident.
6. The owner edited the incident.
7. The owner changed the incident status.
8. The incident data persisted across a browser refresh.
9. Canceling deletion preserved the record.
10. Confirming deletion removed the record.
11. The deleted record stayed absent after refreshing the list.
12. Shutting down the API produced unknown operational results and preserved historical observations.
13. Restarting the API and refreshing restored healthy operational observations.

### Phase 1C owner verification

Repeat this procedure for future regression testing.

1. Start the API and Vite as described above. Confirm liveness and readiness are healthy and compare the displayed API artifact identity with `/api/version`. For a default Debug build, verify version `0.1.0` and `Not provided` for both optional values.
2. Create an incident with a unique smoke-test title. Edit its title, description, and status, then reload the page and verify the submitted values persisted.
3. Open and cancel the delete dialog, verify the record remains, then confirm deletion and verify it stays absent after refreshing the list.
4. Stop the API while leaving Vite running. Refresh the operational status and verify that failed observations display as unknown with any previous results labeled historical. Restart the API on the same development target and confirm that a manual refresh restores the observations.
5. Run the frontend checks above and verify `dist/index.html` and its assets exist. Confirm the production JavaScript does not contain the development API upstream `http://127.0.0.1:5080`. Record the check results together with the browser smoke test.

A database outage experiment is optional and requires separate owner authorization. Follow the [dedicated LocalDB procedure](#dedicated-localdb-failure-and-recovery) with the dedicated lab database and its existing safeguards. Leave `OpsForge_Dev` and `OpsForge_Phase1Tests` online. Keep the write-capable dashboard and API local.

## API containerization

Phase 2A is technically accepted after static review, cross-phase lockfile integrity verification, and both owner Docker builds and runtime smoke tests.

### Image design and build context

Build from the repository root with [the API Dockerfile](../src/OpsForge.Api/Dockerfile). The SDK stage and runtime stage use Ubuntu Noble images pinned by version tag and multi-platform index digest. The owner build explicitly selects `linux/amd64`. A tag describes the base version, while the pinned index digest fixes its platform manifests. The image ID shown by local image inspection identifies the local result. A future published image will have its own registry manifest digest. Update base tags and digests together under review. Retest the image after an update, and coordinate SDK changes with an explicitly approved update to `global.json`.

The API [context allowlist](../src/OpsForge.Api/Dockerfile.dockerignore) admits the production API source, project and lockfile, `appsettings.json`, `global.json`, and `NuGet.Config`. It excludes host build outputs, development configuration and launch settings, other projects, tests, Git metadata, review files, local data, and secret files by default. Docker uses this file to filter its build context. Git uses `.gitignore` to decide how to treat untracked paths. Review the allowlist when adding production source directories or shared MSBuild files. The owner BuildKit builds succeeded with the reviewed allowlist. Static inspection identified the intended production inputs. A successful build establishes that its required inputs were available. Transfer figures alone cannot establish which files were excluded.

Restore uses the API project alone in locked mode. Restore and publish both use Release, framework-dependent output, and `UseAppHost=false`. The project and lock manifests are copied first. Application source enters after restore, and the optional metadata arguments appear only at publish. This lets source edits and metadata changes reuse the restore layer. Publish uses `--no-restore` and only its output enters the runtime image.

### Runtime contract and release metadata

The runtime uses Production configuration, listens on container port 8080, and launches `dotnet OpsForge.Api.dll` directly as PID 1 with the official non-root UID 1654 (`APP_UID`). The local experiment publishes the port exclusively on 127.0.0.1, drops all capabilities, and sets no-new-privileges. Docker Engine 28.0.0 or later is required for the local port-publishing procedure.

Container runtime settings use `ConnectionStrings__OpsForge` and `OpsForge__Health__ReadinessTimeoutSeconds`. The readiness timeout defaults to 3 seconds and accepts values from 1 through 10. The smoke test uses synthetic credentials and a closed loopback port **inside** the container. This exercises the unavailable-database response without reaching SQL Server or Windows LocalDB. Expect `GET /health/live` to return 200 with healthy JSON, `GET /health/ready` to return 503 with unhealthy JSON, and `GET /api/version` to return 200 after that readiness failure. The container should still be running. Liveness and readiness remain distinct API contracts. A Docker image health check is deferred.

The optional build arguments `OPSFORGE_COMMIT_SHA` and `OPSFORGE_BUILD_TIMESTAMP_UTC` map to the existing MSBuild metadata properties. A supplied SHA consists of 40 lowercase hex digits. A supplied timestamp uses UTC in `yyyy-MM-ddTHH:mm:ssZ` form. Runtime environment values cannot change metadata already embedded at publish time. The smoke build uses deliberately synthetic values. Omitted arguments leave both response fields null. Changing the timestamp can change the published assembly even when the source revision is the same. Keep secrets out of build arguments and image layers.

### Phase 2A acceptance

The API image passed static code review, cross-phase lockfile integrity verification, and both owner builds and runtime smoke tests. The accepted design uses a multi-stage build with versioned and digest-pinned .NET SDK 10.0.400 and ASP.NET Core runtime 10.0.15 bases. Linux locked restore uses the cached manifest layers, and the framework-dependent Release publish supplies the files for the non-root runtime. Release identity is embedded at build time. Deployment settings remain runtime configuration. The owner smoke tests exercise loopback-only publishing, graceful shutdown, and cleanup restricted to the experiment container.

The Phase 1 NuGet lockfile hashes were reproduced exactly by converting the current LF bytes to CRLF in memory. The Phase 1 commit and current HEAD contain identical LF blobs. No dependency changes were detected.

#### Owner Docker build results

Both local `linux/amd64` builds used the reviewed Dockerfile and pinned base images.

| Variant | Local image ID | Reported inspection size (bytes) |
| --- | --- | ---: |
| `opsforge-api:phase2a-smoke` | `sha256:9a850eae6aba686efcabfff2c0310c08b3f123b852e1a13ad6408525347600d6` | 462640356 |
| `opsforge-api:phase2a-default` | `sha256:187e258b0a4e0917b72717b65f814ca7740bbc6f234f69b5c2f8d343ced152ce` | 462640425 |

The owner reported approximately 463 MB of disk usage and 128 MB of content size for each image. The local image IDs matched the exported manifest-list digests in the owner's Docker environment. Both results are local builds. Registry publication and inspection of a registry artifact remain future work.

| Reported BuildKit operation | Synthetic build | Default build |
| --- | ---: | ---: |
| SDK base preparation | 63.7 s | — |
| ASP.NET Core runtime base preparation | 27.1 s | — |
| Build-context transfer | 47.87 kB | 1.51 kB |
| Manifest and source COPY | — | CACHED |
| Locked NuGet restore | 12.1 s | CACHED |
| Release publish | 3.4 s | 3.4 s |
| Image export | 2.6 s | 2.6 s |

The transfer figures describe bytes reported by BuildKit for each build. The complete logical context size and proof of sensitive-file exclusion cannot be derived from those figures. The timing entries are for individual operations. BuildKit can run operations in parallel, and no total duration is inferred.

#### Owner runtime results

Both owner experiments reported PASS. The reviewed records agree on image and container identity, `linux/amd64`, the entrypoint `dotnet OpsForge.Api.dll`, configured UID 1654, container port 8080, the non-privileged configuration, all capabilities dropped with none added, and the configured no-new-privileges option.

| Recorded check | Synthetic image | Default image |
| --- | --- | --- |
| Liveness | HTTP 200, `healthy` | HTTP 200, `healthy` |
| Readiness against the unavailable SQL target | HTTP 503, `unhealthy` | HTTP 503, `unhealthy` |
| API version after readiness failure | HTTP 200, `0.1.0` | HTTP 200, `0.1.0` |
| Commit SHA | `0123456789abcdef0123456789abcdef01234567` | `null` |
| Build timestamp | `2026-01-02T03:04:05Z` | `null` |
| Final container state | `exited`, exit code `0`, `OOMKilled=false` | `exited`, exit code `0`, `OOMKilled=false` |

Both shutdown logs show the application started in Production and shut down normally. The owner smoke-test PASS also covers effective UID 1654 for the container user and PID 1, `CapEff=0`, `NoNewPrivs=1`, both .NET runtimes at 10.0.15, absence of the SDK, the expected files under `/app`, and absence of development configuration, source, and host build directories there. The procedure checks the live port bindings on `127.0.0.1` (18080 and 18081), that each container stays running after the HTTP checks, and that cleanup removes only the current experiment container. Those assertions passed according to the owner. The saved exit records have no active port mappings.

#### Verification boundaries

The Phase 2A readiness check used an unavailable SQL target. See the [Phase 3 acceptance record](#phase-3-acceptance) for live SQL connectivity, migrations and Compose networking. Security scanning and broader supply-chain verification remain future work. Versioned and pinned inputs improve repeatability. Bit-identical reproducibility has not been established. Keep unauthenticated write endpoints local. Docker Engine access remains restricted in the agent sandbox.

### Owner verification after code review

From the OpsForge repository root, run the following blocks in order in the same Windows PowerShell 5.1 or PowerShell 7 console. The builds, pulls, container execution and cleanup all belong to the owner after review. Use the local Linux amd64 context. The first block checks the endpoint, Engine, and Buildx, and defines a wrapper that checks Docker exit codes.

```powershell
$ErrorActionPreference = 'Stop'
$opsDockerCli = (Get-Command docker.exe -ErrorAction Stop).Source
$opsDockerContext = & $opsDockerCli context show
if ($LASTEXITCODE -ne 0 -or !$opsDockerContext) { throw 'Cannot determine Docker context.' }
$opsDockerEndpoints = & $opsDockerCli context inspect $opsDockerContext --format '{{json .Endpoints}}'
if ($LASTEXITCODE -ne 0 -or !$opsDockerEndpoints) { throw 'Cannot inspect Docker context.' }
$opsDockerEndpoint = ($opsDockerEndpoints | ConvertFrom-Json).docker.Host
if ($opsDockerEndpoint -notmatch '^npipe:////\./pipe/[^/]+$') {
    throw 'Select a local Docker Desktop context in your own console.'
}
if ($env:BUILDX_BUILDER) { throw 'Use an owner console without a BUILDX_BUILDER override.' }

function Invoke-OpsForgeDocker {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    & $opsDockerCli --context $opsDockerContext @args
    if ($LASTEXITCODE -ne 0) { throw "Docker $($args[0]) failed with exit code $LASTEXITCODE." }
}

Invoke-OpsForgeDocker version
Invoke-OpsForgeDocker info --format 'OS={{.OperatingSystem}} type={{.OSType}} arch={{.Architecture}}'
Invoke-OpsForgeDocker buildx version
$engine = Invoke-OpsForgeDocker version --format '{{json .Server}}' | ConvertFrom-Json
$engineVersion = [regex]::Match($engine.Version, '^\d+\.\d+\.\d+')
if (!$engineVersion.Success -or [version]($engineVersion.Value) -lt [version]'28.0.0' -or
    $engine.Version -match '(?i)-(rc|beta|alpha)' -or $engine.Os -cne 'linux' -or $engine.Arch -cne 'amd64') {
    throw 'Smoke testing requires a local Linux amd64 Engine at version 28.0.0 or later.'
}
```

Build both local tags using the same Dockerfile and pinned bases. Use the plain build output to see whether the second build reports `CACHED` on the restore step. Run the builds consecutively in the same builder with unchanged restore inputs. The default build omits both metadata arguments.

```powershell
$opsSmokeImage = 'opsforge-api:phase2a-smoke'
$opsDefaultImage = 'opsforge-api:phase2a-default'
$opsSyntheticSha = '0123456789abcdef0123456789abcdef01234567'
$opsSyntheticTime = '2026-01-02T03:04:05Z'
$opsBuild = @('build', '--progress=plain', '--platform=linux/amd64', '--file', 'src/OpsForge.Api/Dockerfile')

Invoke-OpsForgeDocker @opsBuild --tag $opsSmokeImage --build-arg "OPSFORGE_COMMIT_SHA=$opsSyntheticSha" --build-arg "OPSFORGE_BUILD_TIMESTAMP_UTC=$opsSyntheticTime" .
Invoke-OpsForgeDocker @opsBuild --tag $opsDefaultImage .
```

Define the HTTP checks. Startup uses one monotonic 15-second observation budget and a shared cancellation deadline. Only a refused loopback connection is retried during startup. The next delay is capped by the remaining budget. Unexpected HTTP responses and malformed JSON fail immediately. After startup, readiness and version each have a separate six-second client timeout. The synthetic version test compares the exact timestamp token in the response JSON, independent of automatic date conversion by the shell. The default test checks that both properties are present and contain JSON null.

```powershell
Add-Type -AssemblyName System.Net.Http

function Read-OpsForgeResponse($Client, [string]$Uri, [System.Threading.CancellationToken]$Token) {
    $response = $Client.GetAsync($Uri, [System.Net.Http.HttpCompletionOption]::ResponseContentRead, $Token).GetAwaiter().GetResult()
    try {
        [pscustomobject]@{
            Code = [int]$response.StatusCode
            Raw = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        }
    } finally { $response.Dispose() }
}

function Read-OpsForgeJson($Response, [int]$ExpectedCode, [string]$Route) {
    if ($Response.Code -ne $ExpectedCode) {
        throw "$Route returned HTTP $($Response.Code), expected $ExpectedCode."
    }
    try { $body = ConvertFrom-Json -InputObject $Response.Raw -ErrorAction Stop }
    catch { throw "$Route returned malformed JSON." }
    if ($body -isnot [pscustomobject] -or $Response.Raw.TrimStart() -notmatch '^\{') {
        throw "$Route did not return a JSON object."
    }
    $body
}

function Test-OpsForgeConnectionRefused([Exception]$Failure) {
    for ($cause = $Failure; $null -ne $cause; $cause = $cause.InnerException) {
        if ($cause -is [System.Net.Sockets.SocketException]) {
            return $cause.SocketErrorCode -eq [System.Net.Sockets.SocketError]::ConnectionRefused
        }
    }
    return $false
}

function Wait-OpsForgeLiveness($Client, [string]$BaseUrl) {
    $budget = [TimeSpan]::FromSeconds(15)
    $reply = $null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $deadline = [System.Threading.CancellationTokenSource]::new($budget)
    try {
        while ($clock.Elapsed -lt $budget -and !$deadline.IsCancellationRequested) {
            try {
                $reply = Read-OpsForgeResponse $Client "$BaseUrl/health/live" $deadline.Token
                break
            } catch {
                if ($deadline.IsCancellationRequested -or $clock.Elapsed -ge $budget) {
                    throw 'Startup observation exceeded its 15-second deadline.'
                }
                if (!(Test-OpsForgeConnectionRefused $_.Exception)) { throw }
            }

            $delayMs = [int][Math]::Min(250, [Math]::Floor(($budget - $clock.Elapsed).TotalMilliseconds))
            if ($delayMs -le 0 -or $deadline.IsCancellationRequested) { break }
            [System.Threading.Tasks.Task]::Delay($delayMs, $deadline.Token).GetAwaiter().GetResult()
        }
        if ($null -eq $reply -or $deadline.IsCancellationRequested -or $clock.Elapsed -ge $budget) {
            throw 'Startup observation exceeded its 15-second deadline.'
        }
        $reply
    } finally { $deadline.Dispose() }
}

function Confirm-OpsForgeVersion($Response, [switch]$Synthetic) {
    $version = Read-OpsForgeJson $Response 200 '/api/version'
    foreach ($field in @('version', 'commitSha', 'buildTimestampUtc')) {
        if ($null -eq $version.PSObject.Properties[$field]) { throw "Version response is missing $field." }
    }
    if ($version.version -cne '0.1.0') { throw 'Unexpected API version.' }

    if ($Synthetic) {
        $rawTimestamp = '"buildTimestampUtc"\s*:\s*"' + [regex]::Escape($opsSyntheticTime) + '"\s*(?=[,}])'
        if ($version.commitSha -cne $opsSyntheticSha -or $Response.Raw -cnotmatch $rawTimestamp) {
            throw 'The version response does not match the synthetic build inputs.'
        }
    } elseif ($null -ne $version.commitSha -or $null -ne $version.buildTimestampUtc) {
        throw 'The default version response must contain JSON null for both optional fields.'
    }
}

function Confirm-OpsForgeHttp([int]$HostPort, [switch]$Synthetic) {
    $baseUrl = "http://127.0.0.1:$HostPort"
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(6)
    try {
        $live = Wait-OpsForgeLiveness $client $baseUrl
        if ((Read-OpsForgeJson $live 200 '/health/live').status -cne 'healthy') {
            throw 'Liveness did not report healthy.'
        }

        $ready = Read-OpsForgeResponse $client "$baseUrl/health/ready" ([System.Threading.CancellationToken]::None)
        if ((Read-OpsForgeJson $ready 503 '/health/ready').status -cne 'unhealthy') {
            throw 'Readiness did not report unhealthy.'
        }

        $version = Read-OpsForgeResponse $client "$baseUrl/api/version" ([System.Threading.CancellationToken]::None)
        Confirm-OpsForgeVersion $version -Synthetic:$Synthetic
        $live, $ready, $version
    } finally { $client.Dispose() }
}
```

Define image inspection and the guarded container lifecycle. Each run records its Docker context, name, unique label and image ID before creation. Docker records the container ID in a dedicated cidfile, and successful run output must agree with it. Cleanup checks the recorded identity before stopping or deleting a container. A failed runtime assertion still triggers cleanup, and a cleanup problem accompanies an earlier verification failure. Shutdown and logs are recorded before removal. Abnormal shutdown or failed diagnostics retain the container for owner review.

```powershell
function Get-OpsForgeSmokeState($Run, [string]$ContainerId) {
    if ($Run.context -cne $opsDockerContext -or $ContainerId -cnotmatch '^[a-f0-9]{64}$') {
        throw 'The recorded context or container ID is invalid.'
    }
    $inspection = Invoke-OpsForgeDocker container inspect --format '{{json .}}' $ContainerId | ConvertFrom-Json
    $state = [pscustomobject]@{
        id = $inspection.Id
        name = $inspection.Name
        image = $inspection.Image
        runKey = $inspection.Config.Labels.'org.opsforge.smoke.run'
        user = $inspection.Config.User
        running = $inspection.State.Running
        status = $inspection.State.Status
        exitCode = $inspection.State.ExitCode
        oomKilled = $inspection.State.OOMKilled
        ports = $inspection.NetworkSettings.Ports
        capDrop = $inspection.HostConfig.CapDrop
        capAdd = $inspection.HostConfig.CapAdd
        privileged = $inspection.HostConfig.Privileged
        securityOpt = $inspection.HostConfig.SecurityOpt
    }
    if ($state.id -cne $ContainerId -or $state.name -cne ('/' + $Run.name) -or
        $state.runKey -cne $Run.runKey -or $state.image -cne $Run.imageId) {
        throw 'Container identity does not match the recorded experiment. Leave it untouched.'
    }
    $state
}

function Save-OpsForgeSmokeLogs([string]$ContainerId, [string]$EvidenceDir) {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $lines = @(& $opsDockerCli --context $opsDockerContext logs --tail 100 $ContainerId 2>&1)
    $logExit = $LASTEXITCODE
    [IO.File]::WriteAllLines((Join-Path $EvidenceDir 'container.log'), [string[]]$lines)
    if ($logExit -ne 0) { throw "Docker logs failed with exit code $logExit. See container.log." }
}

function Complete-OpsForgeSmoke($Run, [string]$ContainerId, [string]$EvidenceDir, [switch]$RequireRunning) {
    $beforeStop = Get-OpsForgeSmokeState $Run $ContainerId
    $stopFailure = $null
    if ($beforeStop.running) {
        try { Invoke-OpsForgeDocker stop --time 10 $ContainerId | Out-Null }
        catch { $stopFailure = $_ }
    }

    $afterStop = Get-OpsForgeSmokeState $Run $ContainerId
    $afterStop | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $EvidenceDir 'exit.json') -Encoding UTF8
    Save-OpsForgeSmokeLogs $ContainerId $EvidenceDir

    if ($null -ne $stopFailure) { throw $stopFailure }
    if ($RequireRunning -and !$beforeStop.running) {
        throw "The container exited before the graceful stop check. See $EvidenceDir."
    }
    if ($afterStop.status -cne 'exited' -or $afterStop.exitCode -ne 0 -or $afterStop.oomKilled -ne $false) {
        throw "Unexpected shutdown. Inspect the retained container and evidence in $EvidenceDir."
    }
    Invoke-OpsForgeDocker rm $ContainerId | Out-Null
}

function Confirm-OpsForgeRuntime($ImageInfo, $Run, [string]$ContainerId) {
    $state = Get-OpsForgeSmokeState $Run $ContainerId
    $port = $state.ports.PSObject.Properties['8080/tcp']
    $bindings = @()
    if ($null -ne $port -and $null -ne $port.Value) { $bindings = @($port.Value) }
    if (!$state.running -or $state.user -cne '1654' -or $bindings.Count -ne 1 -or
        @($state.ports.PSObject.Properties).Count -ne 1 -or
        $bindings[0].HostIp -cne '127.0.0.1' -or $bindings[0].HostPort -cne [string]$Run.hostPort) {
        throw 'Unexpected container user, running state or host port binding.'
    }
    if ($state.privileged -ne $false -or @($state.capDrop) -notcontains 'ALL' -or
        $null -ne ($state.capAdd | Select-Object -First 1) -or
        !($state.securityOpt -match '^no-new-privileges[:=]true$')) {
        throw 'Unexpected container capability or no-new-privileges configuration.'
    }

    $effectiveUid = Invoke-OpsForgeDocker exec $ContainerId id -u
    $processStatus = Invoke-OpsForgeDocker exec $ContainerId cat /proc/1/status
    if ($effectiveUid -cne '1654' -or
        !($processStatus -match '^Uid:\s+\d+\s+1654\s+\d+\s+\d+\s*$') -or
        !($processStatus -match '^CapEff:\s+0+\s*$') -or
        !($processStatus -match '^NoNewPrivs:\s+1\s*$')) {
        throw 'Effective UID or PID 1 security flags differ from the expected runtime identity.'
    }

    $runtimes = @(Invoke-OpsForgeDocker exec $ContainerId dotnet --list-runtimes)
    $sdks = @(Invoke-OpsForgeDocker exec $ContainerId dotnet --list-sdks)
    if (!($runtimes -match '^Microsoft\.NETCore\.App 10\.0\.16 ') -or
        !($runtimes -match '^Microsoft\.AspNetCore\.App 10\.0\.16 ') -or $sdks.Count -ne 0) {
        throw 'Expected .NET and ASP.NET Core 10.0.16 runtimes and no installed SDK.'
    }

    $appFiles = @(Invoke-OpsForgeDocker exec $ContainerId ls -1A /app)
    foreach ($file in @('OpsForge.Api.dll', 'OpsForge.Api.deps.json', 'OpsForge.Api.runtimeconfig.json', 'appsettings.json')) {
        if ($appFiles -cnotcontains $file) { throw "Published file is missing: $file." }
    }
    $unexpected = @(Invoke-OpsForgeDocker exec $ContainerId find /app '(' '(' -type d '(' -name src -o -name bin -o -name obj -o -name tests -o -name .git -o -name Migrations -o -name Incidents -o -name Operations -o -name Data -o -name Properties ')' ')' -o '(' -type f '(' -name '*.cs' -o -name '*.csproj' -o -name packages.lock.json -o -name appsettings.Development.json ')' ')' ')' -print)
    if ($unexpected.Count -ne 0 -or $appFiles -contains 'appsettings.Development.json') {
        throw "Found source, build or development-only files in /app: $($unexpected -join ', ')."
    }
    $ImageInfo | ConvertTo-Json -Depth 8
    $state | ConvertTo-Json -Depth 8
    $processStatus | Where-Object { $_ -match '^(Uid|CapEff|NoNewPrivs):' }
    $runtimes
    $appFiles
}

function Invoke-OpsForgeSmoke([string]$Image, [string]$Name, [int]$HostPort, [switch]$Synthetic) {
    $containerId = $null
    $verificationFailure = $null
    $cleanupFailure = $null

    $inspection = Invoke-OpsForgeDocker image inspect --format '{{json .}}' $Image | ConvertFrom-Json
    $imageInfo = [pscustomobject]@{
        id = $inspection.Id
        tags = $inspection.RepoTags
        os = $inspection.Os
        arch = $inspection.Architecture
        size = $inspection.Size
        entrypoint = $inspection.Config.Entrypoint
        ports = $inspection.Config.ExposedPorts
        user = $inspection.Config.User
    }
    if ($imageInfo.os -cne 'linux' -or $imageInfo.arch -cne 'amd64' -or $imageInfo.tags -cnotcontains $Image -or
        $imageInfo.id -cnotmatch '^sha256:[a-f0-9]{64}$' -or $imageInfo.size -le 0 -or $imageInfo.user -cne '1654' -or
        @($imageInfo.entrypoint).Count -ne 2 -or $imageInfo.entrypoint[0] -cne 'dotnet' -or
        $imageInfo.entrypoint[1] -cne 'OpsForge.Api.dll' -or $null -eq $imageInfo.ports.PSObject.Properties['8080/tcp']) {
        throw "Unexpected image configuration for $Image."
    }

    if (@(Invoke-OpsForgeDocker container ls -a --format '{{.Names}}') -ccontains $Name) {
        throw "Existing container $Name will be left untouched."
    }
    if (Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object LocalPort -eq $HostPort) {
        throw "Host port $HostPort is occupied."
    }

    $runKey = [guid]::NewGuid().ToString('N')
    $evidenceDir = Join-Path ([IO.Path]::GetTempPath()) "opsforge-phase2a-$runKey"
    New-Item -ItemType Directory -Path $evidenceDir | Out-Null
    $cidFile = Join-Path $evidenceDir 'container.cid'
    $run = [pscustomobject]@{
        context = $opsDockerContext
        name = $Name
        runKey = $runKey
        imageId = $imageInfo.id
        hostPort = $HostPort
    }
    $run | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evidenceDir 'run.json') -Encoding UTF8
    $imageInfo | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $evidenceDir 'image.json') -Encoding UTF8
    Write-Host "Evidence directory: $evidenceDir"

    $unavailableSql = 'Server=tcp:127.0.0.1,1;Database=OpsForge_Phase2A_Smoke;User ID=phase2a_placeholder;Password=synthetic_not_a_secret;Encrypt=True'
    try {
        Invoke-OpsForgeDocker image history $imageInfo.id --format '{{.Size}} | {{.CreatedBy}}' |
            Tee-Object -FilePath (Join-Path $evidenceDir 'history.txt')
        $opsRun = @(
            'run', '--detach', '--pull=never', '--name', $Name, '--cidfile', $cidFile,
            '--label', "org.opsforge.smoke.run=$runKey", '--publish', "127.0.0.1:$($HostPort):8080/tcp",
            '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges=true',
            '--env', "ConnectionStrings__OpsForge=$unavailableSql",
            '--env', 'OpsForge__Health__ReadinessTimeoutSeconds=3', $imageInfo.id
        )
        $started = @(Invoke-OpsForgeDocker @opsRun)
        if ($started.Count -ne 1 -or $started[0] -cnotmatch '^[a-f0-9]{64}$') {
            throw 'Docker did not return a single container ID.'
        }
        $containerId = $started[0]
        if ((Get-Content -Raw -LiteralPath $cidFile).Trim() -cne $containerId) {
            throw 'Docker run output differs from the recorded container ID.'
        }

        Confirm-OpsForgeRuntime $imageInfo $run $containerId
        $checks = @(Confirm-OpsForgeHttp $HostPort -Synthetic:$Synthetic)
        $checks | ConvertTo-Json -Depth 5 | Tee-Object -FilePath (Join-Path $evidenceDir 'http.json')
        if (!(Get-OpsForgeSmokeState $run $containerId).running) {
            throw 'The API container did not remain running after the HTTP checks.'
        }
    } catch { $verificationFailure = $_ }
    finally {
        try {
            if (!$containerId -and (Test-Path -LiteralPath $cidFile -PathType Leaf)) {
                $containerId = (Get-Content -Raw -LiteralPath $cidFile).Trim()
            }
            if ($containerId) {
                Complete-OpsForgeSmoke $run $containerId $evidenceDir -RequireRunning:($null -eq $verificationFailure)
            }
        } catch { $cleanupFailure = $_ }
    }

    if ($verificationFailure) {
        if ($cleanupFailure) { Write-Warning "Cleanup also failed: $($cleanupFailure.Exception.Message)" }
        throw $verificationFailure
    }
    if ($cleanupFailure) { throw $cleanupFailure }
    Write-Host "PASS for $Image. Evidence: $evidenceDir"
}
```

Run both variants. Each experiment reports the image ID, local tag, platform, actual byte size and history. It verifies the configured entrypoint, UID and exposed port, the bound host port, effective UID of the exec user and PID 1, effective capabilities and no-new-privileges, runtime versions, absence of SDK, and published application files. The readiness check precedes the version request. Both optional fields must match the synthetic values for the first image and be null for the second. A healthy shutdown has status exited, exit code 0, and OOMKilled false. Save the two printed evidence directory paths. Both local images are retained for review.

```powershell
Invoke-OpsForgeSmoke -Image $opsSmokeImage -Name 'opsforge-phase2a-api-smoke' -HostPort 18080 -Synthetic
Invoke-OpsForgeSmoke -Image $opsDefaultImage -Name 'opsforge-phase2a-api-default' -HostPort 18081
```

### Recover an interrupted experiment

Run the context check and define the helper functions above in a new console if needed. Skip the build and smoke invocations. Use the printed evidence directory from the interrupted run. The cidfile identifies the container when available. If absent, the exact recorded name resolves the candidate ID, and the identity check still requires the recorded context, label, name, and image ID. If the check fails or the container has already been removed, stop recovery at that point.

```powershell
$evidenceDir = 'C:\path\to\the\printed\opsforge-phase2a-evidence-directory'
$run = Get-Content -Raw -LiteralPath (Join-Path $evidenceDir 'run.json') | ConvertFrom-Json
if ($run.context -cne $opsDockerContext) { throw 'The recorded experiment uses another Docker context.' }

$cidFile = Join-Path $evidenceDir 'container.cid'
if (Test-Path -LiteralPath $cidFile -PathType Leaf) {
    $id = (Get-Content -Raw -LiteralPath $cidFile).Trim()
} else {
    $id = Invoke-OpsForgeDocker container inspect --format '{{.Id}}' $run.name
}
Get-OpsForgeSmokeState $run $id | ConvertTo-Json -Depth 8
Complete-OpsForgeSmoke $run $id $evidenceDir
```

If the normal recovery reports an abnormal exit, inspect the saved logs and exit record. When the exact recorded container has exited or was created without ever starting, the following commands save the final evidence and remove it. Manual cleanup of a failed or incomplete experiment does not count as a successful smoke test.

```powershell
$state = Get-OpsForgeSmokeState $run $id
if ($state.running -or $state.status -notin @('exited', 'created')) {
    throw 'Review the stop failure before attempting removal.'
}
$state | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $evidenceDir 'exit.json') -Encoding UTF8
Save-OpsForgeSmokeLogs $id $evidenceDir
Invoke-OpsForgeDocker rm $id
```

## Frontend containerization

Phase 2B is accepted. The owner passed both the earlier runtime smoke test and the final run of the portable verification script on the existing frontend and API images.

The build uses pinned Node.js 24.18.0 on Debian Bookworm slim and npm 11.16.0 from the Node distribution. The Dockerfile checks the exact versions before a manifest-first npm install with `npm ci --include=dev`, then runs the existing `npm run build`. The frontend directory is the build context. Its allowlist includes the TypeScript tests, test setup, and Vitest configuration needed by the existing typecheck. The runtime receives only the built `dist` files and the Nginx configuration. Revisit the allowlist when adding source directories, static files or build configuration. Update a base tag and digest together through review. Node.js 24.18.1 is a later security release. A separately approved toolchain update and security verification are required before production deployment.

Nginx runs in the foreground as UID 101 on port 8080 and inherits the base image's SIGQUIT stop signal. It serves `/srv/opsforge` and resolves `opsforge-api` on the dedicated bridge through Docker DNS at `127.0.0.11`. Compose can preserve the alias. Future Azure deployment needs a separate decision about the resolver and service address. The browser uses its current origin for API, health and static requests. The proxy preserves the URI, query, method and body, passes through upstream status and body, avoids replay, and sets `no-store`. The smoke procedure exercises GET requests only. Header handling preserves the browser Host and replaces forwarded client address and scheme at this local hop. Forwarded headers do not establish client identity.

HTML and SPA fallback use `no-cache`. Hashed JavaScript and CSS use one-year immutable caching for 200, 206 and 304 responses. Missing hashed assets use `no-store` with HTTP 404. A dotted final path segment is treated as a static file, so a client-side route containing a dot in its final segment returns 404 unless a matching static file exists. Missing static assets never receive the SPA document. Review this rule if the application adds client-side routes with dotted final segments.

Nginx timeouts apply to connection establishment and inactivity between successive writes or reads. The browser retains its existing overall request budgets. The verification client uses its own 24-second per-request timeout and a monotonic 60-second polling window so it can observe Nginx gateway responses. Polling retries only explicitly allowed conditions and gives each started request its full budget. The readiness check keeps its three-second API setting. DNS `valid=5s` controls cache validity. Recovery also depends on resolver and API startup behavior.

### Owner build and smoke checks after code review

Use the following two blocks from the repository root if you need to build the frontend image. If the verified images are already available, go directly to the standalone smoke test below. Use the local Linux amd64 Docker Desktop Engine (28.0.0 or later). The owner performs the Docker operations after code review.

#### 1. Inspect the local environment

```powershell
$ErrorActionPreference = 'Stop'
$contextOutput = & docker.exe context show
if ($LASTEXITCODE -ne 0 -or !$contextOutput) { throw 'Cannot determine Docker context.' }
$context = $contextOutput.Trim()

function Invoke-OpsDocker {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    & docker.exe --context $context @args
    if ($LASTEXITCODE -ne 0) { throw "Docker $($args[0]) failed with exit code $LASTEXITCODE." }
}

$endpoints = Invoke-OpsDocker context inspect $context --format '{{json .Endpoints}}' | ConvertFrom-Json
if ($endpoints.docker.Host -notmatch '^npipe:////\./pipe/[^/]+$' -or $env:BUILDX_BUILDER) {
    throw 'Use the local Docker Desktop context and its default builder.'
}
$engine = Invoke-OpsDocker version --format '{{json .Server}}' | ConvertFrom-Json
$engineVersion = [regex]::Match($engine.Version, '^\d+\.\d+\.\d+')
if (!$engineVersion.Success -or [version]($engineVersion.Value) -lt [version]'28.0.0' -or
    $engine.Version -match '(?i)-(rc|beta|alpha)' -or $engine.Os -ne 'linux' -or $engine.Arch -ne 'amd64') {
    throw 'Use a local Linux amd64 Engine at version 28.0.0 or later.'
}

foreach ($id in @(Invoke-OpsDocker network ls --quiet)) {
    Invoke-OpsDocker network inspect --format '{{.Name}} {{json .IPAM.Config}}' $id
}
Get-NetRoute -AddressFamily IPv4 | Where-Object DestinationPrefix -ne '0.0.0.0/0' |
    Sort-Object DestinationPrefix | Select-Object DestinationPrefix, InterfaceAlias, NextHop
```

Compare the proposed `172.30.24.0/28` against the Docker subnets and relevant host and VPN routes above. A more general route can also overlap. If it overlaps, choose a free subnet and update the gateway and three container addresses together below. Leave existing networks and routes untouched.

#### 2. Establish the evidence location and build the frontend image

```powershell
$runKey = [guid]::NewGuid().ToString('N')
$run = [pscustomobject]@{
    Key = $runKey
    Context = $context
    Network = "opsforge-phase2b-$runKey"
    Web = "opsforge-phase2b-$runKey-web"
    ApiA = "opsforge-phase2b-$runKey-api-a"
    ApiB = "opsforge-phase2b-$runKey-api-b"
    Subnet = '172.30.24.0/28'
    Gateway = '172.30.24.1'
    WebIp = '172.30.24.2'
    ApiAIp = '172.30.24.3'
    ApiBIp = '172.30.24.4'
    HostPort = 18082
    NetworkId = $null
    WebId = $null
    ApiAId = $null
    ApiBId = $null
    WebImageId = $null
    ApiImageId = $null
}
$label = "org.opsforge.phase2b.run=$($run.Key)"
$evidence = Join-Path ([IO.Path]::GetTempPath()) "opsforge-phase2b-$($run.Key)"
New-Item -ItemType Directory -Path $evidence | Out-Null
Write-Host "Evidence directory: $evidence"

function Write-OpsEvidence([string]$File, $Value) {
    $json = ConvertTo-Json -InputObject $Value -Depth 10
    [IO.File]::WriteAllText((Join-Path $evidence $File), $json + [Environment]::NewLine,
        [Text.UTF8Encoding]::new($false))
}

Write-OpsEvidence 'run.json' $run
Write-OpsEvidence 'cleanup.json' ([pscustomobject]@{ status = 'not-started' })

$nodeBase = 'docker.io/library/node:24.18.0-bookworm-slim@sha256:6f7b03f7c2c8e2e784dcf9295400527b9b1270fd37b7e9a7285cf83b6951452d'
$nginxBase = 'ghcr.io/nginx/nginx-unprivileged:1.30.9-alpine-slim@sha256:169b069632fc542f6cee7a4bc7df2c50c27364faa26df14a0fbff44ea2092607'
Invoke-OpsDocker buildx imagetools inspect $nodeBase
Invoke-OpsDocker buildx imagetools inspect $nginxBase

$apiTag = 'opsforge-api:phase2a-smoke'
$expectedApiId = 'sha256:9a850eae6aba686efcabfff2c0310c08b3f123b852e1a13ad6408525347600d6'
$apiImage = Invoke-OpsDocker image inspect $apiTag --format '{{json .}}' | ConvertFrom-Json
if ($apiImage.Id -cne $expectedApiId -or $apiImage.Os -ne 'linux' -or $apiImage.Architecture -ne 'amd64') {
    throw 'The local API image does not match the accepted Phase 2A image.'
}
$run.ApiImageId = $apiImage.Id
Write-OpsEvidence 'run.json' $run

$webTag = "opsforge-web:phase2b-$($run.Key)"
Invoke-OpsDocker build --platform linux/amd64 --progress=plain --tag $webTag --file src/OpsForge.Web/Dockerfile src/OpsForge.Web
$webImage = Invoke-OpsDocker image inspect $webTag --format '{{json .}}' | ConvertFrom-Json
if ($webImage.Os -ne 'linux' -or $webImage.Architecture -ne 'amd64' -or
    $webImage.Config.User -ne '101' -or $webImage.Config.StopSignal -ne 'SIGQUIT' -or
    $null -eq $webImage.Config.ExposedPorts.PSObject.Properties['8080/tcp'] -or
    $webImage.Config.Entrypoint -notcontains '/docker-entrypoint.sh' -or
    $webImage.Config.Cmd -notcontains 'daemon off;') {
    throw 'Unexpected frontend image configuration.'
}
$run.WebImageId = $webImage.Id
Write-OpsEvidence 'run.json' $run
Write-OpsEvidence 'images.json' @(
    [pscustomobject]@{
        tag = $apiTag; id = $apiImage.Id; os = $apiImage.Os; arch = $apiImage.Architecture
        size = $apiImage.Size; user = $apiImage.Config.User
    }
    [pscustomobject]@{
        tag = $webTag; id = $webImage.Id; os = $webImage.Os; arch = $webImage.Architecture
        size = $webImage.Size; user = $webImage.Config.User; stopSignal = $webImage.Config.StopSignal
        entrypoint = $webImage.Config.Entrypoint; command = $webImage.Config.Cmd
        exposedPorts = $webImage.Config.ExposedPorts; nodeBase = $nodeBase; nginxBase = $nginxBase
    }
)
```

The build must pass the toolchain checks, locked install, typecheck and Vite production build. A repeat build with the same builder and unchanged inputs can demonstrate a cached `npm ci`. BuildKit transfer size describes transferred bytes.

#### Run the smoke test against existing images

The owner verified the frontend build and image inspection for `opsforge-web:phase2b-d5ee887aa8a849209a9965330347a222`, including the Node.js and npm checks, `npm ci`, typecheck and Vite production build. Docker inspection reported 29849255 bytes. The first owner attempts did not complete runtime verification. An earlier attempt recorded static HTML and asset cache responses, including conditional HTTP 304, and a gateway HTTP 502 before the API joined. The original console transcript identifies the earlier failure as the combined Nginx process identity or flags assertion, without identifying which individual check failed. A later attempt failed in the local PowerShell HTTP helper after trying to use a disposed client. Its frontend container exited normally and cleanup completed.

The owner subsequently ran the runtime-assertion correction successfully on the two existing images. The frontend used Nginx 1.30.8 as PID 1 with effective UID 101, zero effective capabilities and NoNewPrivs set to 1. All 63 individual runtime checks passed. The root document returned HTTP 200 with `no-cache`. The hashed JavaScript returned HTTP 200 and a conditional HTTP 304 with immutable cache headers. Missing assets returned HTTP 404. The gateway returned HTTP 502 before API registration and HTTP 504 during API absence. The frontend remained available. The API was replaced at a different IP under the same alias. Liveness, unhealthy readiness and version recovered as expected. The frontend container ID, start time and restart count stayed the same. The owner confirmed all three browser checks. All three containers exited cleanly and the experiment network was removed. The recorded cleanup result was `passed=true`. The experiment has no measured recovery-duration metric.

The owner subsequently passed the full smoke test with the portable verification script. The artifact manifest matched the inspected image IDs, both API containers returned the expected release metadata, and the recorded cleanup result was `passed=true`. See [Phase 2 consolidated verification](#phase-2-consolidated-verification) for the final evidence.

Run the standalone script from the repository root in a fresh PowerShell process. Verification requires a local image reference and the full expected image ID for each artifact. Use IDs recorded independently in the corresponding build evidence. An image reference such as a tag selects the image to inspect. The script compares the result to the expected ID and starts the verified ID with `--pull=never`.

For independently built local images with both optional API metadata fields unset:

```powershell
$frontendId = Read-Host 'Frontend image ID from the intended build record'
$apiId = Read-Host 'API image ID from the intended build record'
powershell.exe -NoProfile -File .\scripts\verification\Test-FrontendContainer.ps1 `
    -FrontendImage 'opsforge-web:local' -ExpectedFrontendImageId $frontendId `
    -ApiImage 'opsforge-api:local' -ExpectedApiImageId $apiId -ExpectedApiVersion '0.1.0'
$LASTEXITCODE
```

Use the references from your build and set `-ExpectedApiVersion` to the intended release version. Omit an optional metadata parameter to require JSON `null` for that field. Supply `-ExpectedCommitSha` as 40 lowercase hex digits and `-ExpectedBuildTimestampUtc` in `yyyy-MM-ddTHH:mm:ssZ` format when the corresponding metadata is part of the build. These checks are independent. Both fields must be present in the API response.

To reproduce the accepted owner run on the same existing images:

```powershell
powershell.exe -NoProfile -File .\scripts\verification\Test-FrontendContainer.ps1 `
    -FrontendImage 'opsforge-web:phase2b-d5ee887aa8a849209a9965330347a222' `
    -ExpectedFrontendImageId 'sha256:b63c6e68501d87a992a76e6e0d4ae04481cfc21a6884659c4f1f64f6e78e5406' -ExpectedNginxVersion '1.30.8' `
    -ApiImage 'opsforge-api:phase2a-smoke' `
    -ExpectedApiImageId 'sha256:9a850eae6aba686efcabfff2c0310c08b3f123b852e1a13ad6408525347600d6' `
    -ExpectedApiVersion '0.1.0' -ExpectedCommitSha '0123456789abcdef0123456789abcdef01234567' `
    -ExpectedBuildTimestampUtc '2026-01-02T03:04:05Z'
$LASTEXITCODE
```

For PowerShell 7, replace `powershell.exe` with `pwsh.exe`. Before typing `CREATE`, compare the proposed `172.30.24.0/28` with the Docker subnets and relevant host and VPN routes printed by the script. If it overlaps, choose a free subnet and use `-Subnet`, `-Gateway`, `-FrontendAddress`, `-ApiAAddress` and `-ApiBAddress` together. Use `-HostPort` to select a free loopback port if 18082 is occupied. Follow the three browser prompts without closing the browser tab between stages.

The script creates a fresh experiment token, temporary evidence directory and HTTP client for each invocation. A collapsed exception message is insufficient to identify transport failures: `failure.json` saves the failing stage, exception details, full inner-exception chain and script stack trace. A disposed HTTP client is a local harness error and is never retried. A failed runtime or cleanup check exits nonzero. A smoke-test PASS requires successful assertions, owner confirmations and clean resource removal. Keep the printed evidence directory private.

The frontend runtime stage saves the raw effective UID output, PID 1 status, process listing and Nginx process snapshot in `frontend-runtime-observations.json`. The process listing is diagnostic. The checks use numeric process IDs and the kernel's process status and command line to identify the Nginx master and workers. `frontend-runtime-checks.json` records the expected and observed values for each check even when checks fail. If collection fails, the observations file retains the data captured up to that point.

The procedure expects HTML and SPA paths to return 200 with `text/html` and `no-cache`. It checks every JavaScript or CSS reference emitted in the HTML, exercises conditional revalidation of one hashed asset using its ETag or Last-Modified, and requires the same immutable policy on HTTP 304. If the build emits no standalone CSS, there is nothing to fetch for CSS. Missing hashed JavaScript and CSS still require 404 and `no-store`. The 206 policy is statically configured and range requests are outside this procedure.

With the API absent, the frontend must still serve HTML and Nginx must return HTTP 502 or 504 with `no-store` for liveness. After each API start, the proxy must return 200 healthy, 503 unhealthy JSON and 200 version with the expected release metadata supplied for that run. API A must have left the bridge before API B joins under the same alias. The inspected IPs must differ. The frontend container ID, start time and restart count must stay unchanged. This exercises container replacement. It provides no separate result for restarting one API container. Browsers must show API-proxy failure as unknown with historical values, then restore liveness and version on manual refresh. The intentionally unavailable SQL target keeps readiness unhealthy throughout both API runs. No incident write is part of the smoke test.

A successful run ends with clean exits and owner-confirmed browser observations, plus removal of this experiment's containers and bridge. Evidence includes inspected image properties, network membership and addresses, HTTP status and cache headers, config, process identity, exit records and logs. Unexpected HTTP responses, transport failures, browser checks and cleanup failures remain failures.

#### Recover an interrupted experiment

Select the original local Docker context and run recovery in a fresh process. Supply the saved evidence directory at the prompt.

```powershell
$interruptedEvidence = Read-Host 'Evidence directory for the interrupted run'
powershell.exe -NoProfile -File .\scripts\verification\Test-FrontendContainer.ps1 -RecoverFrom $interruptedEvidence
$LASTEXITCODE
```

Recovery verifies context, ownership label, image and resource identity. It writes results to a new temporary directory and leaves the source evidence untouched. A complete recovery is recorded as cleanup, independently of smoke-test acceptance. If a container is retained after an abnormal exit, review the new exit record and logs, then inspect the recorded exact ID in the original context. The owner may remove that specific stopped container after verifying its recorded ID, name, image and experiment label. Repeat recovery to remove the dedicated bridge after it is empty. Leave any resource with a different token, ID or image untouched. The local images are retained for review.

## Phase 2 consolidated verification

Phase 2A API containerization, Phase 2B frontend containerization and Phase 2C consolidated verification are accepted. Phase 2 is complete. Both owner API builds and runtime smoke tests passed. The combined frontend/API smoke test passed before the portability update, and the updated script passed static review, offline PowerShell regression checks and the final owner runtime test on the same images.

| Area | Consolidated findings |
| --- | --- |
| Build and runtime boundaries | The API uses the pinned .NET 10.0.400 SDK and ASP.NET Core 10.0.15 runtime. Linux locked restore uses the committed NuGet lockfile, and the framework-dependent Release publish copies only published output into the runtime. The frontend uses pinned Node.js 24.18.0 and npm 11.16.0 for `npm ci --include=dev` and the existing Vite build. The pinned Nginx 1.30.8 runtime receives only the browser distribution and Nginx configuration. Owner builds confirmed both paths. |
| Build context | The reviewed deny-by-default allowlists statically match 20 known API inputs from the repository root and 23 known frontend inputs from the frontend directory. The frontend inputs include TypeScript test files needed by typecheck. The allowlists exclude local dependency directories and build output. BuildKit transfer figures do not prove which files were excluded. |
| Image footprint | The synthetic API image inspected at 462640356 bytes, and the default API image at 462640425 bytes. The owner reported about 463 MB disk usage and 128 MB content size for each API image. The frontend inspected at 29849255 bytes, with reported disk usage of 29.9 MB and content size of 8.38 MB. These are local image observations. |
| API runtime and metadata | The .NET runtime image ran as UID 1654 with dropped capabilities and no-new-privileges. The owner verified the published `/app` layout, the two 10.0.15 runtimes and absence of the SDK. With the controlled unavailable SQL target, liveness returned 200 and readiness returned 503. The synthetic and default images returned the supplied release metadata and JSON null metadata respectively. The API used the exec-form `dotnet OpsForge.Api.dll` entrypoint and shut down cleanly. |
| Frontend runtime, cache, and proxy | The owner verified non-root Nginx (UID 101), 12 worker processes, zero effective capabilities and NoNewPrivs set to 1. The document root contained an HTML shell and a hashed JavaScript bundle. HTML and SPA routes used `no-cache`. The bundle used immutable caching on HTTP 200 and 304, and missing assets returned 404. Proxied health and metadata responses used `no-store`. The frontend runtime had neither Node.js nor npm. |
| Ports, isolation, and replacement | The API-only smoke tests published loopback ports. In the combined test, only the frontend published a loopback port. The API stayed on the dedicated bridge and was replaced at a different IP under the same `opsforge-api` alias. The proxy returned an expected gateway error during absence, then recovered through DNS without restarting the frontend. The frontend exit record and logs show graceful SIGQUIT shutdown. Cleanup passed. |

The final owner run exited with code `0`. Its `expected-artifacts.json` matched the local image inspection and the images recorded for the run. Both API instances returned version `0.1.0`, commit `0123456789abcdef0123456789abcdef01234567`, and build timestamp `2026-01-02T03:04:05Z`. The final record contains 63 passing runtime assertions, 28 HTTP observations, unchanged frontend identity across five checkpoints, three owner-confirmed browser checks, and `cleanup.passed=true` after removal of the experiment network. The earlier combined test recorded 30 HTTP observations. The [existing-image smoke command](#run-the-smoke-test-against-existing-images) remains available for regression testing.

The replacement test exposed a temporary gateway error and supplied no measured recovery duration. The [Phase 3 acceptance record](#phase-3-acceptance) covers real SQL Server connectivity, persistent storage, migrations and CRUD through Compose. Security scanning, registry publication and production hardening remain future work. Pinned inputs and lockfiles improve repeatability. A bit-for-bit build comparison is outside this verification.

## Local Docker Compose stack

Phase 3 runs the existing API and web images alongside SQL Server 2022 Developer on Linux amd64. Use a local Docker Engine 28 or newer with the Compose v2 plugin or a newer Compose release. Docker Engine 28 fixed local port exposure to other hosts on the same layer-2 network. Keep this stack local because the incident API allows unauthenticated writes. [Docker port publishing](https://docs.docker.com/engine/network/port-publishing/)

Only `web` publishes a port, by default `127.0.0.1:8080`. Set `OPSFORGE_WEB_PORT` in `.env` to select a free port. Nginx resolves `opsforge-api` on `frontend`; the API connects to `sql` on the internal `backend` network. Browser requests use relative paths. Compose scopes container, network and volume names to the project. Use the same project when reusing its volume.

### Local credentials and migration lifecycle

The ignored `.env` stores two different passwords. Use 16–128 ASCII letters, digits, underscores or hyphens for the app password so it can be used safely in both the SQL batch and the connection string. Use strong passwords that satisfy SQL Server password policy. The API receives the `opsforge_app` login, with `SELECT`, `INSERT`, `UPDATE` and `DELETE` on `dbo.Incidents`. It can connect to `OpsForgeCompose` for readiness. Only SQL and the one-shot `migrate` service receive the `sa` password. Docker inspection and anyone with equivalent Engine access can read container environment values. Avoid printing the resolved `docker compose config` or dumping container environments. Use `docker compose config --quiet` to validate configuration. The SQL connection is encrypted and trusts the local self-signed SQL certificate within this Compose setup. Use validated certificates and managed secrets for any future deployment.

SQL health executes `SELECT 1` over an authenticated connection using the database image's `/opt/mssql-tools18/bin/sqlcmd`. Compose pins SQL Server 2022 CU27 GDR2 (engine `16.0.4315.2`). Review and scan this database service independently of the three release images.

On December 10, 2026, Trivy 0.77.0 found 80 policy-blocking occurrences in that SQL Server image. The linux/amd64 CU28 GDR1 candidate (engine `16.0.4335.5`, digest `sha256:aa8b3d8c1fcfbc2613c30c9f47df4cdb83cca7d1af3793809be23d9268dc8aff`) still had four, all CVE-2026-136270 in glibc packages. Keep SQL internal to the local stack. A database image update requires a reviewed scan and a compatibility test on a separate volume.

The migration build generates idempotent SQL from the existing EF Core migrations using the pinned SDK, locked restore and local `dotnet-ef`. Its Ubuntu 24.04 runtime installs Microsoft's ODBC Driver 18 and ODBC-based `sqlcmd` from the official Noble amd64 packages. BuildKit verifies the two package hashes and mounts the installers only for the installation step. Building accepts the Microsoft client package EULAs. The separate SQL Server license setting still controls the database service. The job runs as `mssql` (UID 10001) and uses the existing initialization script. Keep the migration build-context allowlist aligned with production source and shared build inputs.

For release image maintenance, review the pinned Ubuntu archive snapshot alongside each base image. The API installs fixed glibc from that snapshot. The migrator locks Ubuntu debs from its signed indexes and verifies their hashes across eligible download sources before offline installation. The Nginx runtime pins the three BusyBox packages from Alpine's signed v3.24 repository. If an exact package is retired, review its replacement and rescan the candidate before merging. The trusted-main publication gate enforces the same Trivy policy on the transferred images.

On stack startup, `migrate` waits for healthy SQL, creates `OpsForgeCompose` if absent, applies pending migrations and verifies the app login. The API waits for that job to exit successfully. The login is created on first use and retains its password on subsequent runs. Keep `.env` aligned with an existing volume and plan any password rotation explicitly. For an explicit repeat, with a matching volume and one migration job at a time, run `docker compose run --rm --build migrate`. Inspect `docker compose logs migrate` if startup is blocked. Correct the cause and rerun with the same volume. Stop API writes and back up any data you intend to keep before applying future schema changes.

The API container health check uses the Ubuntu runtime's Bash and `/health/live`; SQL health for the application is reported separately by `/health/ready`. Nginx serves the dashboard independently while the API is starting or unavailable. Compose dependencies gate initial startup. Later health failures need operator attention and do not provide failover or restart unhealthy services.

| Operation | Effect on local SQL data |
| --- | --- |
| `docker compose restart sql` | Restarts the existing container with the same named volume. |
| `docker compose up -d --no-deps --force-recreate sql` | Replaces the SQL container and mounts the same project volume. |
| `docker compose down` | Removes the project containers and networks and keeps the named volume. |
| `docker compose down --volumes` | Deletes the project's SQL volume and its data. Reserve for intentional removal after verifying the project and any backup. |

### Phase 3 acceptance

The owner verified the stack on Docker Engine 29.10.1 (`linux/amd64`, `desktop-linux`). Compose configuration validation passed, the `web`, `api` and `migrate` images built using cached steps, and both networks were created. SQL became healthy. The migration service confirmed the migrations and application login and exited with code `0`.

Through Nginx, liveness and readiness returned HTTP 200, and `/api/version` returned `0.1.0` with both optional fields `null`. The owner created and retrieved incident `2` and updated its status to `inProgress`. While SQL was stopped, liveness stayed at 200 and readiness returned 503. Recreating SQL changed the container ID, readiness recovered to 200, and the same incident retained its ID, status and timestamps. DELETE returned 204 and the subsequent GET returned 404.

Only `web` had a host binding, at `127.0.0.1:8080`. `docker compose down` removed all four containers and both networks. The JSON-based mount-name lookup did not yield a usable name, so direct mount identity comparison before and after recreation remained unverified. The owner separately confirmed that `opsforge_sql_data` still existed after shutdown using `docker volume ls` and `docker volume inspect --format '{{.Name}}' opsforge_sql_data`. Incident persistence and post-shutdown volume retention both passed.

This run establishes the proxied API path. Browser behavior, bootstrap on an empty volume, a measured readiness recovery time and an explicit migration rerun are outside the recorded evidence.

### Owner Compose smoke test

Run from the repository root in Windows PowerShell 5.1 or PowerShell 7 with Docker Desktop using Linux containers. Confirm `docker context show` selects the local Engine and `docker version` shows a Linux amd64 server. Check that the selected loopback port is free. Review and accept the [SQL Server container license](https://go.microsoft.com/fwlink/?linkid=857698) before setting the EULA flag. On first use, generate a private `.env` without printing its values. For an existing Compose volume, keep the matching `.env`.

```powershell
if (-not (Test-Path -LiteralPath .env)) {
    @(
        'OPSFORGE_SQL_ACCEPT_EULA=Y'
        "OPSFORGE_SQL_SA_PASSWORD=Aa9-$([guid]::NewGuid().ToString('N'))"
        "OPSFORGE_SQL_APP_PASSWORD=Aa9-$([guid]::NewGuid().ToString('N'))"
        'OPSFORGE_WEB_PORT=8080'
    ) | Set-Content -LiteralPath .env -Encoding Ascii
}
docker compose config --quiet
if ($LASTEXITCODE -ne 0) { throw 'Compose configuration failed.' }
docker compose up -d --build
if ($LASTEXITCODE -ne 0) { throw 'Compose startup failed.' }
docker compose ps -a
docker compose logs migrate
```

Expect SQL `healthy`, `migrate` exited with code `0`, and the migration log to confirm the app login check succeeded. With the default port, open `http://127.0.0.1:8080` and confirm the dashboard loads. Set `$base` to the actual published port if customized. Both health responses must be HTTP 200 with `status: healthy`. The default Compose build returns version `0.1.0` and both optional fields as JSON `null`.

```powershell
$base = 'http://127.0.0.1:8080'
curl.exe -fsS -i --max-time 5 --retry 10 --retry-connrefused --retry-max-time 30 "$base/health/live"
if ($LASTEXITCODE -ne 0) { throw 'API liveness did not become available.' }
curl.exe -fsS -i --max-time 10 "$base/health/ready"
curl.exe -fsS -i --max-time 10 "$base/api/version"

$create = @{ title = 'Compose persistence check'; status = 'open' } | ConvertTo-Json
$incident = Invoke-RestMethod -Method Post -Uri "$base/api/incidents" -ContentType 'application/json' -Body $create -TimeoutSec 10
$incidentUrl = "$base/api/incidents/$($incident.id)"
Invoke-RestMethod -Uri $incidentUrl -TimeoutSec 10
$update = @{ title = 'Compose persistence check'; status = 'inProgress' } | ConvertTo-Json
Invoke-RestMethod -Method Put -Uri $incidentUrl -ContentType 'application/json' -Body $update -TimeoutSec 10
```

Verify the correct ID and updated `inProgress` status. Stop SQL, check the outage and recreate only SQL. Liveness should stay HTTP 200 and readiness should return HTTP 503 with `status: unhealthy` during the outage. Wait for readiness to return HTTP 200 with `status: healthy`, then retrieve the same updated incident before deleting it.

```powershell
$beforeSql = docker compose ps -q sql
$mountName = '{{range .Mounts}}{{if eq .Destination "/var/opt/mssql"}}{{.Name}}{{end}}{{end}}'
$sqlVolume = docker inspect --format $mountName $beforeSql
docker compose stop sql
curl.exe -sS -i --max-time 10 "$base/health/live"
curl.exe -sS -i --max-time 10 "$base/health/ready"
docker compose up -d --no-deps --force-recreate --wait --wait-timeout 180 sql
if ($LASTEXITCODE -ne 0) { throw 'SQL recreation failed.' }
$afterSql = docker compose ps -q sql
if (!$beforeSql -or !$afterSql -or $beforeSql -eq $afterSql) { throw 'Expected a new SQL container.' }
if (!$sqlVolume -or (docker inspect --format $mountName $afterSql) -ne $sqlVolume) { throw 'Expected the original SQL volume.' }
curl.exe -fsS -i --max-time 5 --retry 10 --retry-max-time 30 "$base/health/ready"
if ($LASTEXITCODE -ne 0) { throw 'API readiness did not recover.' }
Invoke-RestMethod -Uri $incidentUrl -TimeoutSec 10
curl.exe -sS -i --max-time 10 -X DELETE $incidentUrl
curl.exe -sS -i --max-time 10 $incidentUrl
```

Expect HTTP 204 for deletion and HTTP 404 when retrieving the deleted row. Before shutdown, verify that web has the only host binding and the host IP is `127.0.0.1`. API and SQL should have no port bindings. Confirm the named volume still exists after shutdown.

```powershell
foreach ($service in 'web', 'api', 'sql') {
    $container = docker compose ps -q $service
    docker inspect --format '{{.Name}} {{json .HostConfig.PortBindings}}' $container
}
docker compose down
docker volume inspect --format '{{.Name}}' $sqlVolume
```

## Continuous integration

[OpsForge CI](../.github/workflows/ci.yml) runs for PRs targeting `main`, pushes to `main` and manual dispatches. A newer run cancels an older run for its event and PR or ref. Every job uses a separate `ubuntu-24.04` GitHub-hosted runner. Checkout is read-only with credential persistence disabled, and fork PRs use the `pull_request` event without repository secrets.

| Job | Work | Outputs |
| --- | --- | --- |
| Backend | Locked .NET restore, Release build and separate database-independent and [SQL tests](#run-sql-server-integration-tests). | Two TRX reports. |
| Frontend | Verify the pinned Node.js and npm versions, run `npm ci`, lint, Vitest and the type-checked production build. | Vitest JUnit report. |
| Container builds | After both test jobs pass, validate Compose and build the API, web and migration images with their existing contexts. Inspect the platform, runtime user and entrypoint. | Images loaded into the job's Docker Engine and build logs. |
| CI Gate | Reads all three required job results even when a dependency fails or is skipped. | Successful only if all three results are `success`. |

Caches reuse NuGet downloads, npm downloads and BuildKit layers. The package caches use committed lockfiles and each image has a separate BuildKit cache scope. Cold runs still restore and build from locked inputs. Artifacts retain test evidence from a particular run for seven days, including failed test runs when reports were produced.

### Local CI commands

Run these from the repository root in PowerShell. Use [the existing toolchain versions](../global.json) and the frontend's [Node version](../src/OpsForge.Web/.nvmrc) and [npm requirement](../src/OpsForge.Web/package.json). The SQL test command needs Docker.

```powershell
dotnet restore OpsForge.slnx --configfile NuGet.Config --locked-mode -p:Configuration=Release
dotnet build OpsForge.slnx --configuration Release --no-restore
dotnet test tests/OpsForge.Api.Tests/OpsForge.Api.Tests.csproj -c Release --no-build --no-restore --filter 'Category!=SqlServer' --results-directory TestResults/backend --logger 'trx;LogFileName=database-independent.trx' -- RunConfiguration.TreatNoTestsAsError=true
dotnet test tests/OpsForge.Api.Tests/OpsForge.Api.Tests.csproj -c Release --no-build --no-restore --filter 'Category=SqlServer' --results-directory TestResults/backend --logger 'trx;LogFileName=sql-server.trx' -- RunConfiguration.TreatNoTestsAsError=true

Push-Location src/OpsForge.Web
try {
    node --version
    npm.cmd --version
    npm.cmd ci --include=dev
    npm.cmd run lint
    npm.cmd test -- --reporter=default --reporter=junit --outputFile.junit=../../TestResults/frontend/vitest.xml
    npm.cmd run build
} finally { Pop-Location }
```

The workflow's Compose step uses configuration-only fixture values with `docker compose --env-file .env.example config --quiet`. The three Docker builds and metadata checks are defined in the [workflow](../.github/workflows/ci.yml). That job checks packaging. The [Compose smoke test](#owner-compose-smoke-test) exercises local stack behavior separately.

### First PR workflow acceptance

1. After review, the owner pushes the Phase 4 branch and opens a PR to `main`. In **Actions → OpsForge CI**, check that **Backend** and **Frontend** start independently, **Container builds** succeeds after both, and **CI Gate** succeeds last. Confirm all five SQL tests ran and inspect the two TRX files and the JUnit file.
2. On any failure, open the failing job, expand the failing step and download the available reports from the run summary. On a separate draft PR, introduce a deliberate test failure to demonstrate that **Container builds** is skipped and **CI Gate** fails. Close or correct the draft afterwards.
3. In repository settings, configure a ruleset or branch protection for `main` that requires the **CI Gate** status check from GitHub Actions. Select the check name as displayed after the first run. A successful workflow supplies a check result. The repository rule enforces it at merge time.

The owner reported a successful first GitHub Actions run in 8m 26s with five artifacts. Backend ran in 1m 9s, Frontend in 33s, Container builds in 6m 55s and CI Gate in 12s. This records the visible job results and artifact count. Individual report contents, an intentional failure run and branch protection settings were outside that evidence.

## Container releases

GHCR is the registry at `ghcr.io`. It stores three image repositories under the lowercase repository owner, `opsforge-api`, `opsforge-web` and `opsforge-migrate`. Each release uses the tag `sha-<full-commit>-<run-id>-<attempt>` on all three. A tag is a movable name. Consume `repository@sha256:...` from the release manifest for a specific registry manifest. Docker's local image identity depends on its image store. The Buildx configuration digest hashes the image configuration, which includes the layer DiffIDs. The registry manifest digest hashes the manifest bytes, which reference that configuration and the registry layers.

PRs and manual runs execute CI without publishing. For a trusted `main` push, Container builds captures one commit and UTC timestamp for the API build arguments. All three images get the same OCI source, revision, created and application version labels. The job checks `/api/version` on the release API image and exports the already verified images with `docker save`. The publish job downloads only the artifact ID emitted by that run and attempt, checks its archive checksum, loads it and compares the loaded platform, image config and root filesystem fingerprints. This avoids rebuilding on the second runner. Archive compression, upload and download increase the duration of a main run. The temporary archive expires after one day. The single-platform Docker exporter and push carry the image and labels. BuildKit provenance, SBOM attestations and signatures are outside this release format.

Trivy scans all three loaded images for OS and library vulnerabilities before GHCR login. Publication fails if any scan fails, any Critical is reported or any High has a fixed version. Full JSON results, including findings that do not block publication, are kept for seven days when available. Coverage depends on Trivy's detection and vulnerability databases at scan time. Broader supply-chain checks and an exception policy remain later work.

Only **Publish release images** receives `packages: write`. It authenticates to GHCR with the job's automatically provided `GITHUB_TOKEN` and checks all three tag names for availability before pushing. If the registry cannot confirm availability, publication stops. Tags use the run and attempt to avoid collisions between workflow runs. The job hashes the stored registry manifests, resolves each digest-pinned reference again and checks its configuration digest against Buildx. Take the manifest artifact as the release record only after the publish job succeeds. It identifies the version, source commit, build time, run and attempt, platform and three verified image references. The artifact expires after 30 days under the applicable repository retention policy. The images have a separate package lifecycle.

A rerun must use **Re-run all jobs** so the producer and publisher use the new attempt. A failed or cancelled publication can leave some tags uploaded. It produces no completed release record, and a new attempt uses different tags. Retain or remove remnants according to the owner's package policy. `CI Gate` continues to report verification independently.

### First publication acceptance

The repository owner confirmed a successful publication job after the Phase 5 remediation merged.

1. Open a PR to `main` and verify the four Phase 4 jobs behave as before and **Publish release images** is skipped. Confirm that a failed CI gate leaves publication skipped.
2. After owner review and merge, open **Actions → OpsForge CI** for the `main` push. Verify the API version check, image transfer and identity checks, Trivy policy, the three GHCR digests and the **Publish release images** conclusion. If a scan blocks publication, review the scan artifact and update the affected dependency or base image under a separate change before retrying.
3. Download `opsforge-release-<run-id>-<attempt>` from the successful run. Check version, SHA and UTC timestamp against the run and pull the three references on an authorized Docker host:

```powershell
$release = ./scripts/deployment/Read-ReleaseManifest.ps1 -Path ./release-manifest.json -Repository Sivem4/OpsForge
foreach ($reference in $release.Images.Values) {
    docker pull --platform $release.Platform $reference
    if ($LASTEXITCODE -ne 0) { throw "Pull failed for $reference" }
}
```

Find the packages under the owner's GitHub **Packages** tab. The `org.opencontainers.image.source` label links each image to this repository. For an existing package without Actions access, a package admin can grant it to the repository in package settings. New GHCR packages default to private. Use an authorized pull for private packages. An owner who intentionally wants anonymous pulls can open each package's settings and change visibility in the Danger Zone. Review the intended visibility first. [GitHub Container registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry) · [Package access and visibility](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility)

## Deploy a published release

Use PowerShell 7.5 or later, a local Linux amd64 Docker Engine and Docker Compose. Review and accept the SQL Server Developer and Microsoft client EULAs before passing `-AcceptSqlEula`. Download and extract `release-manifest.json` from **Publish release images** in a successful trusted-main run on GitHub Actions. Keep a local copy for as long as you need that release. For private images, use an existing authorized Docker login for `ghcr.io` with package read access. A manifest records the release identity and its digests. Source authenticity depends on obtaining it from the trusted run or a trusted copy.

Run a throwaway acceptance check before selecting a retained deployment project. The check pulls the published API, Web and Migrator digests and creates a fresh SQL database on a unique Compose volume. It removes its temporary project and SQL data after verification.

```powershell
pwsh -NoProfile -File ./scripts/deployment/Deploy-OpsForgeRelease.ps1 -Mode Smoke -Repository Sivem4/OpsForge -Manifest ./release-manifest.json -Port 18086 -AcceptSqlEula
```

For a retained local deployment, choose a project beginning with `opsforge-deploy-` and a free loopback port. Choose two different strong passwords, 16–128 ASCII letters, digits, underscores or hyphens, and retain them privately for that SQL volume. PowerShell prompts here keep passwords out of command history. They remain visible to users who can inspect the containers.

```powershell
$env:OPSFORGE_DEPLOY_SQL_SA_PASSWORD = Read-Host 'Deployment SQL administrator password' -MaskInput
$env:OPSFORGE_DEPLOY_SQL_APP_PASSWORD = Read-Host 'Deployment SQL application password' -MaskInput
try {
    pwsh -NoProfile -File ./scripts/deployment/Deploy-OpsForgeRelease.ps1 -Repository Sivem4/OpsForge -Manifest ./release-manifest.json -Project opsforge-deploy-local -Port 18086 -AcceptSqlEula
} finally {
    Remove-Item Env:OPSFORGE_DEPLOY_SQL_SA_PASSWORD, Env:OPSFORGE_DEPLOY_SQL_APP_PASSWORD
}
```

Open `http://127.0.0.1:18086`. Only Web is published. `compose.deploy.yaml` uses published images and a project-scoped SQL volume. Lower-level Compose commands need the same validated deployment inputs. The development stack continues to use `compose.yaml` and its own configuration.

Stop with the same project and saved manifest. This removes its containers and networks and preserves the SQL volume.

```powershell
pwsh -NoProfile -File ./scripts/deployment/Deploy-OpsForgeRelease.ps1 -Mode Stop -Repository Sivem4/OpsForge -Manifest ./release-manifest.json -Project opsforge-deploy-local
```

For manual release selection, download the manifest from the particular successful publication run and pass its path explicitly. Use a new project for a fresh database. To reuse an existing project, stop its containers, retain its credentials and assess application/schema compatibility and backups before applying any migrations. Switching image digests cannot undo an incompatible schema or data change. Keep the saved manifest needed for stopping or redeploying while its registry digests remain available.

### Automated staging verification

After publication succeeds on a trusted push to `main`, **Verify published release in temporary staging** pulls by digest with read-only package access. It downloads the manifest by the producer's artifact ID, checks the artifact digest, and compares the embedded commit, run and attempt to the current job. Each pulled image must match the validated manifest and its release labels. The runner also compares the created containers' image IDs with the verified images. No GitHub Environment configuration is required. Private packages must grant this repository Actions read access via package linkage or package settings.

The temporary environment checks SQL health and migration exit status before exercising the API and frontend through Nginx. It tests CRUD and verifies that a migration rerun preserves the incident. HTTP checks, Compose startup and the job have timeouts. Failures report the stage and bounded service state without collecting application logs, connection strings or environment values. Cleanup removes only that newly allocated runner project and its volume. The job reports verification independently from publication and CI.

The separate SQL Server image keeps the accepted development digest. Its package findings and compatibility require separate assessment. Phase 5's gate covers the three published images and does not establish full-stack vulnerability compliance. This environment is temporary and accessible only on the runner. Persistent staging, production promotion, Azure and broader observability are deferred.

## Verify deployment and rollback

The owner passed both local scenarios on published GHCR releases after the Phase 7 merge. The hosted drill has separate pending acceptance. See the [security policy](security.md#release-identity-and-provenance) for verifying newer releases and selecting a historical baseline.

Choose a **Last Known Good** baseline whose publication came from trusted `main`, whose exact digest set passed staging verification, and whose application and schema behavior you have reviewed. Choose a distinct candidate from a successful trusted publication. Use the actual release manifests and check the commit, run, attempt and artifact in GitHub Actions. Retain the manifests and their registry digests while you need to recover those releases.

Review the two releases for compatibility against the shared database, including application behavior, data invariants and configuration. The drill requires matching SHA-256 hashes for `migrations.sql` and `init.sh` extracted from the two verified migrator images. This proves the matching-artifact condition. Application/schema compatibility also requires human review. For a schema-changing rollout use an expand-contract strategy where feasible. Make additive changes first, keep both versions compatible during the transition, move data and traffic, then remove obsolete structures after the rollback window. Before operating on real data, plan consistent backups, verify restoration and define what data could be lost. Switching application digests leaves schema and data changes in place.

### Local acceptance

Use PowerShell 7.5 or later, a local Linux amd64 Docker Engine, Compose and an unused loopback port. If needed, use an existing authorized GHCR login. Download and extract the two trusted artifacts as `baseline.json` and `candidate.json` outside the repository. Accept the SQL Server Developer and client EULAs and explicitly approve the pair's compatibility. Run from the repository root with the actual manifest paths.

```powershell
pwsh -NoProfile -File ./scripts/deployment/Invoke-OpsForgeRollbackDrill.ps1 -Repository Sivem4/OpsForge -BaselineManifest ./baseline.json -CandidateManifest ./candidate.json -Port 18087 -ApproveSchemaCompatibility -AcceptSqlEula
```

By default the command runs both scenarios, sequentially, with fresh Compose projects, SQL volumes and credentials. `-Scenario CandidateSuccess` or `-Scenario Rollback` runs one scenario. Keep the loopback endpoint exclusive to the drill. Database credentials are generated in memory and available to Docker administrators through container inspection. The script reuses the same credentials and SQL volume within each scenario.

The success scenario must end with `candidateStatus = Accepted`, `recovery = NotAttempted` and the candidate as `verifiedActiveRelease`. The recovery scenario first exercises all real candidate checks and then injects a deliberate failure. It must end with `candidateStatus = Rejected`, `injectedFailure = true`, `rollbackEligibility = Eligible`, `recovery = BaselineRestoredAndVerified` and the baseline as `verifiedActiveRelease`. Both reports must show verified incident and volume preservation, `cleanup = ProjectAndVolumeRemoved` and `verificationPassed = true`. The verified active release records what passed before teardown. A real candidate failure or unsuccessful cleanup produces a failed command.

If migration completion, database health, image identity, data or volume identity cannot be verified, the script can stop for operator intervention. It attempts to stop Web and API and preserves the temporary project for inspection. Use the reported project name with `docker ps -a --filter label=com.docker.compose.project=<project>` and the corresponding network and volume label filters to identify its resources. If interrupted, check that the original process has ended and inspect `<project>-lock` before removing a stale lock by its exact ID. Inspect the migration status and the database before further work. To retire the identified temporary environment, stop and remove only its Compose containers and networks. Remove its exact named SQL volume separately only after confirming ownership and deciding the drill data is disposable. Keep existing deployment and development volumes. There is no automatic database reset, backup restore or down migration.

### Hosted acceptance

After the workflow is on `main`, open **Actions → Verified rollback drill → Run workflow** and select `main`. Supply the baseline and candidate CI run IDs, attempt numbers and exact release manifest artifact IDs. The artifact link in the successful run identifies its ID. Confirm compatibility review and acceptance of the SQL licenses. The job checks each run, publication step, artifact provenance and digest, then matches the downloaded manifest to the verified commit, run and attempt. Private GHCR packages must permit read access by this repository's Actions token.

Download the `opsforge-rollback-<run-id>-<attempt>` evidence artifact within seven days. Check both JSON outcomes against the local acceptance criteria. The reports omit environment variables, credentials and connection strings. On a failure, inspect the reported phase, eligibility, service state and write-fence status before retrying with a fresh project.

**Recovery Time Objective (RTO)** is the target time for restoring service. The drill reports elapsed seconds from candidate rejection to verified baseline restoration. **Recovery Point Objective (RPO)** is the acceptable amount of data loss measured in time. The drill compares one recorded incident, its timestamps and volume identity across the transition. A production RTO and RPO require agreed targets, measured observations and tested backups. The drill uses a write interruption and a single local database. Its scope is temporary verification.
