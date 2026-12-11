#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BaselineManifest,
    [Parameter(Mandatory)][string]$CandidateManifest,
    [Parameter(Mandatory)][string]$Repository,
    [ValidateSet('Both', 'CandidateSuccess', 'Rollback')][string]$Scenario = 'Both',
    [ValidatePattern('\Aopsforge-drill-[a-z0-9][a-z0-9-]{0,28}\z')][string]$Project,
    [ValidateRange(1024, 65535)][int]$Port = 18087,
    [string]$ReportDirectory,
    [switch]$ApproveSchemaCompatibility,
    [switch]$AcceptSqlEula
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. (Join-Path $PSScriptRoot 'Deployment.Common.ps1')
. (Join-Path $PSScriptRoot 'Rollback.Transaction.ps1')

$readManifest = Join-Path $PSScriptRoot 'Read-ReleaseManifest.ps1'
$baseline = & $readManifest -Path $BaselineManifest -Repository $Repository
$candidate = & $readManifest -Path $CandidateManifest -Repository $Repository
if ($baseline.CommitSha -ceq $candidate.CommitSha -and $baseline.RunId -ceq $candidate.RunId -and
    $baseline.RunAttempt -ceq $candidate.RunAttempt) { throw 'Select two distinct published releases.' }
if (!$ApproveSchemaCompatibility -or !$AcceptSqlEula) {
    throw 'Review both releases for application/schema compatibility and accept the SQL Server Developer and client EULAs.'
}

$dockerPath = (Get-Command docker -CommandType Application | Select-Object -First 1).Source
function Invoke-DrillDocker([int]$Seconds) {
    $start = [Diagnostics.ProcessStartInfo]::new($dockerPath)
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in $args) { $start.ArgumentList.Add([string]$argument) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit($Seconds * 1000)) {
            try { $process.Kill($true) } catch [InvalidOperationException] {}
            throw [TimeoutException]::new('Docker operation timed out. Its state may be indeterminate.')
        }
        $output = $stdout.GetAwaiter().GetResult()
        $null = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "Docker operation exited $($process.ExitCode)." }
        $output -split '\r?\n' | Where-Object { $_ -ne '' }
    } finally {
        $process.Dispose()
    }
}

$context = Invoke-DrillDocker 15 context show
$endpoint = Invoke-DrillDocker 15 context inspect $context --format '{{.Endpoints.docker.Host}}'
if ($endpoint -cnotmatch '\A(unix:///|npipe:////\./pipe/)') { throw 'Select a local Docker Engine context.' }
$native = @('--context', $context)
if ((Invoke-DrillDocker 15 @native info --format '{{.OSType}}/{{.Architecture}}') -cnotmatch '\Alinux/(amd64|x86_64)\z') {
    throw 'Expected a local Linux amd64 Docker Engine.'
}

$inspectDocker = { Invoke-DrillDocker 30 @args }
function Get-DrillReleaseImages($Release) {
    $ids = Get-ReleaseImageIds $Release { Invoke-DrillDocker 150 @args }
    foreach ($role in 'api', 'web', 'migrate') {
        if ($ids[$role] -cnotmatch '\Asha256:[0-9a-f]{64}\z') {
            throw [IO.InvalidDataException]::new("Local release image ID is invalid for $role.")
        }
    }
    $ids
}

function Enter-DrillProjectLock($Release) {
    try {
        Invoke-DrillDocker 20 @native create --pull never --network none --name "$projectName-lock" --label "org.opsforge.drill=$projectName" --entrypoint /bin/true $Release.Images.migrate
    } catch {
        throw 'Project lock unavailable. Another transaction or an interrupted drill may exist.'
    }
}

function Exit-DrillProjectLock($Id) {
    $null = Invoke-DrillDocker 20 @native rm $Id
}

function Test-DrillProjectResources {
    $label = "label=com.docker.compose.project=$projectName"
    [bool](@(Invoke-DrillDocker 20 @native ps -aq --filter $label).Count -or
        @(Invoke-DrillDocker 20 @native network ls -q --filter $label).Count -or
        @(Invoke-DrillDocker 20 @native volume ls -q --filter $label).Count -or
        @(Invoke-DrillDocker 20 @native ps -aq --filter "label=org.opsforge.drill.artifact=$projectName").Count -or
        "${projectName}_sql_data" -in @(Invoke-DrillDocker 20 @native volume ls -q))
}

function Assert-DrillProjectIsEmpty {
    if (Test-DrillProjectResources) { throw 'Project already owns Docker resources. Use a fresh project.' }
}

function Get-DrillMigrationSignature($Release, $ExpectedId) {
    $container = Invoke-DrillDocker 20 @native create --pull never --network none --label "org.opsforge.drill.artifact=$projectName" --entrypoint /bin/true $Release.Images.migrate
    try {
        Assert-ReleaseContainerImage $container $ExpectedId $Release.Images.migrate 'migration artifact' $inspectDocker
        $hashes = foreach ($name in 'migrations.sql', 'init.sh') {
            $path = Join-Path $scratch $name
            $null = Invoke-DrillDocker 20 @native cp "${container}:/opt/opsforge/$name" $path
            $file = Get-Item -LiteralPath $path
            if ($file -isnot [IO.FileInfo] -or $file.LinkType -or !$file.Length) {
                throw [IO.InvalidDataException]::new('Missing or invalid migration artifact.')
            }
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
            Remove-Item -LiteralPath $path
        }
        $hashes -join ':'
    } finally {
        $null = Invoke-DrillDocker 20 @native rm $container
    }
}

function Set-DrillRelease($Release) {
    $env:OPSFORGE_DEPLOY_API_IMAGE = $Release.Images.api
    $env:OPSFORGE_DEPLOY_WEB_IMAGE = $Release.Images.web
    $env:OPSFORGE_DEPLOY_MIGRATE_IMAGE = $Release.Images.migrate
}

function Get-DrillContainer([string]$Service) {
    $id = Invoke-DrillDocker 20 @compose ps -aq $Service
    if ($id -isnot [string] -or $id -cnotmatch '\A[0-9a-f]{12,64}\z') {
        throw [IO.InvalidDataException]::new("Container state is ambiguous for $Service.")
    }
    $id
}

function Get-DrillDatabase($Expected) {
    $id = Get-DrillContainer 'sql'
    $mountFormat = '{{.State.Health.Status}} {{range .Mounts}}{{if eq .Destination "/var/opt/mssql"}}{{.Type}} {{.Name}}{{end}}{{end}}'
    $mount = Invoke-DrillDocker 20 @native inspect --format $mountFormat $id
    $name = "${projectName}_sql_data"
    if ($mount -cne "healthy volume $name") { throw [IO.InvalidDataException]::new('SQL or its expected volume is unhealthy or unverified.') }
    $volume = Invoke-DrillDocker 20 @native volume inspect --format '{{index .Labels "com.docker.compose.project"}}|{{.Name}}|{{.CreatedAt}}' $name
    if ($volume -cnotlike "$projectName|$name|?*") { throw [IO.InvalidDataException]::new('SQL volume ownership is unverified.') }
    if ($Expected -and ($Expected.Id -cne $id -or $Expected.Volume -cne $volume)) {
        throw [IO.InvalidDataException]::new('SQL container or volume identity changed.')
    }
    @{ Id = $id; Volume = $volume; Name = $name }
}

function Assert-DrillMigration($Release, $ExpectedId, $Migration) {
    $id = Get-DrillContainer 'migrate'
    if ($id -cne $Migration) { throw [IO.InvalidDataException]::new('Migration container changed.') }
    Assert-ReleaseContainerImage $id $ExpectedId $Release.Images.migrate 'migrate' $inspectDocker
    if ((Invoke-DrillDocker 20 @native inspect --format '{{.State.Status}}/{{.State.ExitCode}}' $id) -cne 'exited/0') {
        throw [IO.InvalidDataException]::new('Migration completion was not successful.')
    }
}

function Stop-DrillApplication {
    $null = Invoke-DrillDocker 35 @compose stop --timeout 15 web api
    foreach ($id in @(Invoke-DrillDocker 20 @compose ps -aq web api)) {
        if ((Invoke-DrillDocker 20 @native inspect --format '{{.State.Status}}' $id) -cnotin 'exited', 'created', 'dead') {
            throw 'Application writes could not be fenced.'
        }
    }
}

function Invoke-DrillMigration($Release, $ExpectedId, $Database) {
    $null = Get-DrillDatabase $Database
    Set-DrillRelease $Release
    $null = Invoke-DrillDocker 45 @compose up --no-start --no-deps --force-recreate --no-build --pull never migrate
    $id = Get-DrillContainer 'migrate'
    Assert-ReleaseContainerImage $id $ExpectedId $Release.Images.migrate 'migrate' $inspectDocker
    $null = Invoke-DrillDocker 25 @native start $id
    if ((Invoke-DrillDocker 120 @native wait $id) -cne '0') { throw 'Migration did not exit successfully.' }
    Assert-DrillMigration $Release $ExpectedId $id
    $null = Get-DrillDatabase $Database
    $id
}

function Start-DrillApplication($Release, $Ids) {
    $null = Invoke-DrillDocker 45 @compose up --no-start --no-deps --no-build --pull never api web
    $containers = @{}
    foreach ($role in 'api', 'web') {
        $containers[$role] = Get-DrillContainer $role
        Assert-ReleaseContainerImage $containers[$role] $Ids[$role] $Release.Images[$role] $role $inspectDocker
    }
    # Start verified containers directly. Compose must not start another migration implicitly.
    $null = Invoke-DrillDocker 35 @native start $containers.api $containers.web
    Assert-DrillApplication $Release $Ids
}

function Assert-DrillApplication($Release, $Ids) {
    foreach ($role in 'api', 'web') {
        $id = Get-DrillContainer $role
        Assert-ReleaseContainerImage $id $Ids[$role] $Release.Images[$role] $role $inspectDocker
        $format = '{{.State.Status}}|{{range index .NetworkSettings.Ports "8080/tcp"}}{{.HostIp}}:{{.HostPort}}{{end}}'
        $state = Invoke-DrillDocker 20 @native inspect --format $format $id
        if ($state -cmatch '\A(exited|dead|created)\|') {
            throw [InvalidOperationException]::new("Container for $role is stopped after startup.")
        }
        $expected = if ($role -eq 'web') { "running|127.0.0.1:$Port" } else { 'running|' }
        if ($state -cne $expected) {
            throw [IO.InvalidDataException]::new("Container running state or port binding is unverified for $role.")
        }
    }
}

function Start-DrillBaseline($Release, $Ids) {
    Set-DrillRelease $Release
    $null = Invoke-DrillDocker 20 @compose config --quiet
    $sqlImage = Invoke-DrillDocker 20 @compose config --images sql
    $null = Invoke-DrillDocker 180 @native pull --platform $Release.Platform $sqlImage
    $null = Invoke-DrillDocker 250 @compose up -d --no-build --pull never --wait --wait-timeout 220 sql
    $database = Get-DrillDatabase
    $null = Invoke-DrillMigration $Release $Ids.migrate $database
    Start-DrillApplication $Release $Ids
}

function New-DrillIncident {
    $values = @{ title = 'Rollback verification'; description = 'Temporary recovery drill record'; status = 'open' }
    $incident = Read-ResponseJson (Invoke-ReleaseRequest '/api/incidents' -Method POST -Status 201 -Body $values)
    Assert-Incident $incident $incident.id $values
    $utc = '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?(Z|\+00:00)\z'
    if ($incident.id -lt 1 -or $incident.createdAtUtc -cnotmatch $utc -or $incident.updatedAtUtc -cnotmatch $utc) {
        throw 'Invalid incident snapshot.'
    }
    $incident
}

function Assert-DrillData($Incident, $Database) {
    $null = Get-DrillDatabase $Database
    try {
        $found = Read-ResponseJson (Invoke-ReleaseRequest "/api/incidents/$($Incident.id)")
        Assert-Incident $found $Incident.id $Incident
        if ($found.createdAtUtc -cne $Incident.createdAtUtc -or $found.updatedAtUtc -cne $Incident.updatedAtUtc) {
            throw 'Incident timestamps changed.'
        }
    } catch {
        throw [IO.InvalidDataException]::new('Persisted incident values or timestamps are unverified.')
    }
}

function Get-DrillServiceState {
    try { Invoke-DrillDocker 15 @compose ps -a --format '{{.Service}} {{.State}} {{.Health}} {{.ExitCode}}' }
    catch { 'Service state unavailable.' }
}

function Remove-DrillStack($Database) {
    $null = Get-DrillDatabase $Database
    $null = Invoke-DrillDocker 60 @compose down --volumes --timeout 15
    if (Test-DrillProjectResources) { throw 'Temporary resources remain after cleanup.' }
}

$scratch = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "opsforge-drill-$([guid]::NewGuid().ToString('N'))")).FullName
$envFile = Join-Path $scratch 'empty.env'
[IO.File]::WriteAllText($envFile, '')
if (!$ReportDirectory) { $ReportDirectory = $scratch }
$null = New-Item -ItemType Directory -Path $ReportDirectory -Force
$prefix = if ($Project) { $Project } else { 'opsforge-drill-' + [guid]::NewGuid().ToString('N').Substring(0, 16) }
$envValues = @{
    OPSFORGE_DEPLOY_PORT = [string]$Port
    OPSFORGE_DEPLOY_SQL_ACCEPT_EULA = 'Y'
    OPSFORGE_DEPLOY_SQL_SA_PASSWORD = $null
    OPSFORGE_DEPLOY_SQL_APP_PASSWORD = $null
    OPSFORGE_DEPLOY_API_IMAGE = $null
    OPSFORGE_DEPLOY_WEB_IMAGE = $null
    OPSFORGE_DEPLOY_MIGRATE_IMAGE = $null
}
$previous = @{}
$failed = $false
try {
    foreach ($key in $envValues.Keys) {
        $previous[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $envValues[$key])
    }
    $scenarios = if ($Scenario -eq 'Both') { 'CandidateSuccess', 'Rollback' } else { $Scenario }
    foreach ($case in $scenarios) {
        $env:OPSFORGE_DEPLOY_SQL_SA_PASSWORD = 'Sa9-' + [guid]::NewGuid().ToString('N')
        $env:OPSFORGE_DEPLOY_SQL_APP_PASSWORD = 'Ap9-' + [guid]::NewGuid().ToString('N')
        $projectName = "$prefix-$($case.ToLowerInvariant())"
        $compose = $native + @('compose', '--env-file', $envFile, '--project-name', $projectName, '--file',
            (Join-Path $PSScriptRoot '../../compose.deploy.yaml'))
        $result = Invoke-RollbackTransaction $baseline $candidate ($case -eq 'Rollback')
        $json = $result | ConvertTo-Json -Depth 6
        [IO.File]::WriteAllText((Join-Path $ReportDirectory "$projectName.json"), $json)
        Write-Output $json
        if (!$result.verificationPassed) { $failed = $true; break }
    }
} finally {
    foreach ($key in $previous.Keys) { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    Remove-Item -LiteralPath $envFile
}
Write-Host "Rollback drill reports: $ReportDirectory"
if ($failed) { throw 'Drill did not meet its expected outcome. Review the structured report and retained resources.' }
