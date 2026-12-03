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

For an intentional dependency update, make the approved declaration changes, then run `dotnet restore OpsForge.slnx --force-evaluate`. Review both `packages.lock.json` diffs and the direct and transitive versions with `dotnet package list --project OpsForge.slnx --no-restore --include-transitive`. Repeat locked-mode restore, then build and test the updated solution.

EF Core `10.0.11` generated `InitialCreate`. The repository owner verified it with the pinned EF Core `10.0.15` CLI. Use these commands to check the model and generate migration SQL without connecting to a database:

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

`-C` and `TrustServerCertificate=True` are for this local setup. If LocalDB is unavailable, the API can use an approved SQL Server Developer or Express connection string. The Phase 1A SQL tests specifically require the local `MSSQLLocalDB` instance.

The app reads `ConnectionStrings:OpsForge`. The Development default targets `OpsForge_Dev`. For a local override, provide `ConnectionStrings__OpsForge` in the process environment or set the same key in ASP.NET Core User Secrets for the API project. Keep actual credentials out of source, shell transcripts, and shared output. The app opens its database connection when an operation needs it, including in Development.

## Migrate the development database

Run this separately authorized procedure from the repository root after a successful build and migration review. The EF CLI's explicit `--connection` selects the migration target even when development configuration or User Secrets refer to a different database. This example contains no credential.

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
$opsForgeDev = 'Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Dev;Integrated Security=True;Encrypt=True;TrustServerCertificate=True'
dotnet ef database update --project $opsForgeApi --startup-project $opsForgeApi --no-build --connection $opsForgeDev -- --environment Development
if ($LASTEXITCODE -ne 0) { throw 'OpsForge_Dev migration failed.' }
```

## Migrate the integration-test database and opt in

Run this separately authorized procedure from the repository root. The SQL integration tests accept only the documented local instance and dedicated catalog, check the complete target configuration before connecting, and use their own connection string independent of the application settings. Test startup expects the schema to exist. The CRUD test deletes only its uniquely named records, and the constraint tests use transactions that roll back on disposal.

```powershell
$opsForgeApi = 'src/OpsForge.Api/OpsForge.Api.csproj'
$opsForgeTests = 'Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True'
dotnet ef database update --project $opsForgeApi --startup-project $opsForgeApi --no-build --connection $opsForgeTests -- --environment Development
if ($LASTEXITCODE -ne 0) { throw 'OpsForge_Phase1Tests migration failed.' }

$opsForgeSqlResults = Join-Path ([IO.Path]::GetTempPath()) "opsforge-sql-$([guid]::NewGuid())"
$env:OPSFORGE_TEST_SQLSERVER = $opsForgeTests
try {
    dotnet test OpsForge.slnx --no-build --no-restore --filter 'Category=SqlServer' --results-directory $opsForgeSqlResults --logger 'trx;LogFileName=sql-server.trx'
    if ($LASTEXITCODE -ne 0) { throw 'SQL Server integration tests failed.' }
    [xml]$opsForgeTrx = Get-Content -Raw -LiteralPath (Join-Path $opsForgeSqlResults 'sql-server.trx') -ErrorAction Stop
    $opsForgeCounters = $opsForgeTrx.TestRun.ResultSummary.Counters
    if ([int]$opsForgeCounters.executed -ne 5 -or [int]$opsForgeCounters.passed -ne 5) {
        throw "Expected 5 passing SQL Server tests. Inspect $opsForgeSqlResults."
    }
} finally {
    Remove-Item Env:OPSFORGE_TEST_SQLSERVER -ErrorAction SilentlyContinue
}
```

An unset `OPSFORGE_TEST_SQLSERVER` skips the SQL tests. The database-independent command excludes the SQL category. Its HTTP test host blocks database connections.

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
$opsForgeUrl = "$opsForgeBase/$($opsForgeIncident.id)"
$opsForgeLocation = @($opsForgeCreated.Headers['Location'])
if ($opsForgeCreated.StatusCode -ne 201 -or $opsForgeLocation.Count -ne 1 -or $opsForgeLocation[0] -ne $opsForgeUrl) {
    throw 'Expected 201 Created and a matching Location.'
}
Invoke-RestMethod -Uri $opsForgeUrl -UseBasicParsing -ErrorAction Stop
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

Readiness sanitizes physical SQL exceptions to preserve the public health contract. Detailed probe failure classification and observability for operational diagnosis, including the logging policy, remain deferred to Phase 9.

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
