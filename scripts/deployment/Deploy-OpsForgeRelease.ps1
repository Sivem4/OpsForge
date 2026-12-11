#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][string]$Repository,
    [ValidateSet('Deploy', 'Stop', 'Smoke', 'CiSmoke', 'CiCleanup')][string]$Mode = 'Deploy',
    [ValidatePattern('\Aopsforge-deploy-[a-z0-9][a-z0-9-]{0,39}\z')][string]$Project,
    [ValidateRange(1024, 65535)][int]$Port = 18086,
    [switch]$AcceptSqlEula
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$isCi = $Mode -in 'CiSmoke', 'CiCleanup'
$smoke = $Mode -in 'Smoke', 'CiSmoke'
$projectName = $Project
$expected = @{}
$marker = $null
if ($isCi) {
    if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'push' -or
        $env:GITHUB_REF -cne 'refs/heads/main' -or $env:GITHUB_SERVER_URL -cne 'https://github.com' -or
        $env:GITHUB_REPOSITORY -cne $Repository -or !$env:RUNNER_TEMP -or
        $env:GITHUB_SHA -cnotmatch '\A[0-9a-f]{40}\z' -or
        $env:GITHUB_RUN_ID -cnotmatch '\A[1-9][0-9]*\z' -or $env:GITHUB_RUN_ATTEMPT -cnotmatch '\A[1-9][0-9]*\z') {
        throw 'Expected a main push on a GitHub Actions runner with release identity.'
    }
    $expected = @{
        ExpectedCommitSha = $env:GITHUB_SHA
        ExpectedRunId = $env:GITHUB_RUN_ID
        ExpectedRunAttempt = $env:GITHUB_RUN_ATTEMPT
    }
    $projectName = "opsforge-stage-$($env:GITHUB_RUN_ID)-$($env:GITHUB_RUN_ATTEMPT)"
    $marker = Join-Path $env:RUNNER_TEMP "$projectName.started"
    if ($Mode -eq 'CiCleanup') {
        if (!(Test-Path -LiteralPath $marker -PathType Leaf)) { return }
        if ([IO.File]::ReadAllText($marker) -cne $projectName) { throw 'Unexpected staging cleanup marker.' }
    }
} elseif ($smoke) {
    $projectName = 'opsforge-deploy-smoke-' + [guid]::NewGuid().ToString('N')
} elseif (!$projectName) {
    throw 'Specify a separate deployment project beginning with opsforge-deploy-.'
}

$release = & (Join-Path $PSScriptRoot 'Read-ReleaseManifest.ps1') -Path $Manifest -Repository $Repository @expected
if ($Mode -in 'Deploy', 'Smoke', 'CiSmoke' -and !$AcceptSqlEula) {
    throw 'Review and accept the SQL Server Developer and client EULAs first.'
}

$context = docker context show
$endpoint = docker context inspect $context --format '{{.Endpoints.docker.Host}}'
if ($endpoint -cnotmatch '\A(unix:///|npipe:////\./pipe/)') { throw 'Select a local Docker Engine context.' }
$native = @('--context', $context)
if ($Mode -notin 'Stop', 'CiCleanup') {
    $server = docker @native info --format '{{.OSType}}/{{.Architecture}}'
    if ($server -cnotmatch '\Alinux/(x86_64|amd64)\z') { throw 'Expected a local Linux amd64 Docker Engine.' }
}

function Invoke-ReleaseRequest([string]$Path, [string]$Method = 'GET', [int]$Status = 200, $Body) {
    $parameters = @{
        Uri = "http://127.0.0.1:$Port$Path"
        Method = $Method
        NoProxy = $true
        MaximumRedirection = 0
        ConnectionTimeoutSeconds = 5
        OperationTimeoutSeconds = 10
        SkipHttpErrorCheck = $true
    }
    if ($null -ne $Body) {
        $parameters.ContentType = 'application/json'
        $parameters.Body = $Body | ConvertTo-Json -Compress
    }
    $response = Invoke-WebRequest @parameters
    if ($response.StatusCode -ne $Status) {
        throw "$Method $Path returned HTTP $($response.StatusCode), expected $Status."
    }
    $response
}

function Read-ResponseJson($Response) {
    $Response.Content | ConvertFrom-Json -DateKind String -AsHashtable
}

function Assert-Incident($Incident, [long]$Id, $Expected) {
    if ($Incident.id -ne $Id -or $Incident.title -cne $Expected.title -or
        $Incident.description -cne $Expected.description -or $Incident.status -cne $Expected.status) {
        throw 'Incident values differ from the expected persisted values.'
    }
}

function Test-ProjectResources {
    $label = "label=com.docker.compose.project=$projectName"
    [bool](@(docker @native ps -aq --filter $label).Count -or
        @(docker @native volume ls -q --filter $label).Count -or
        @(docker @native network ls -q --filter $label).Count -or
        "${projectName}_sql_data" -in @(docker @native volume ls -q))
}

function Remove-VerificationStack {
    docker @compose down --volumes
    if (Test-ProjectResources) { throw 'Temporary deployment resources remain after cleanup.' }
    if ($marker) { Remove-Item -LiteralPath $marker }
}

function Test-ReleaseSmoke {
    Write-Host 'Waiting for proxied API liveness.'
    for ($attempt = 1; $attempt -le 8; $attempt++) {
        try {
            $live = Read-ResponseJson (Invoke-ReleaseRequest '/health/live')
            if ($live.status -cne 'healthy') { throw 'Liveness response is not healthy.' }
            break
        } catch {
            if ($attempt -eq 8) { throw 'Proxied API liveness check failed.' }
            Start-Sleep -Seconds 2
        }
    }
    Write-Host 'Checking API readiness, release metadata and frontend.'
    $ready = Read-ResponseJson (Invoke-ReleaseRequest '/health/ready')
    if ($ready.status -cne 'healthy') { throw 'API readiness is not healthy.' }
    $version = Read-ResponseJson (Invoke-ReleaseRequest '/api/version')
    if ($version.version -cne $release.ApplicationVersion -or $version.commitSha -cne $release.CommitSha -or
        $version.buildTimestampUtc -cne $release.BuildTimestampUtc) {
        throw 'Proxied API release metadata does not match the manifest.'
    }
    $index = Invoke-ReleaseRequest '/'
    $asset = [regex]::Match($index.Content, '<script\b[^>]*\bsrc="(/assets/[A-Za-z0-9_-]+\.js)"')
    if ($index.Content -cnotmatch '<title>OpsForge</title>' -or !$asset.Success) { throw 'OpsForge web application entry is missing.' }
    $javascript = Invoke-ReleaseRequest $asset.Groups[1].Value
    if (!$javascript.RawContentLength -or $javascript.Headers['Content-Type'] -notmatch 'javascript') {
        throw 'Frontend JavaScript is missing.'
    }

    Write-Host 'Checking incident creation, retrieval and update.'
    $incident = @{ title = 'Staging smoke'; description = 'Temporary deployment verification'; status = 'open' }
    $created = Read-ResponseJson (Invoke-ReleaseRequest '/api/incidents' -Method POST -Status 201 -Body $incident)
    if (($created.id -isnot [long] -and $created.id -isnot [int]) -or $created.id -lt 1) {
        throw 'Incident creation did not return a valid ID.'
    }
    $route = "/api/incidents/$($created.id)"
    Assert-Incident (Read-ResponseJson (Invoke-ReleaseRequest $route)) $created.id $incident
    $incident.title = 'Staging smoke updated'
    $incident.status = 'resolved'
    Assert-Incident (Read-ResponseJson (Invoke-ReleaseRequest $route -Method PUT -Body $incident)) $created.id $incident
    $before = Read-ResponseJson (Invoke-ReleaseRequest $route)
    Assert-Incident $before $created.id $incident

    Write-Host 'Rerunning migrations and checking data preservation and deletion.'
    docker @compose run --rm --no-deps --pull never migrate 2>&1 | Out-Null
    $after = Read-ResponseJson (Invoke-ReleaseRequest $route)
    Assert-Incident $after $created.id $incident
    if (!$before.createdAtUtc -or !$before.updatedAtUtc -or
        $after.createdAtUtc -cne $before.createdAtUtc -or $after.updatedAtUtc -cne $before.updatedAtUtc) {
        throw 'Migration rerun changed the existing incident timestamps.'
    }
    $null = Invoke-ReleaseRequest $route -Method DELETE -Status 204
    $null = Invoke-ReleaseRequest $route -Status 404
}

$envFile = [IO.Path]::GetTempFileName()
$compose = $native + @('compose', '--env-file', $envFile, '--project-name', $projectName, '--file',
    (Join-Path $PSScriptRoot '../../compose.deploy.yaml'))
$variables = @{
    OPSFORGE_DEPLOY_API_IMAGE = $release.Images.api
    OPSFORGE_DEPLOY_WEB_IMAGE = $release.Images.web
    OPSFORGE_DEPLOY_MIGRATE_IMAGE = $release.Images.migrate
    OPSFORGE_DEPLOY_PORT = [string]$Port
    OPSFORGE_DEPLOY_SQL_ACCEPT_EULA = 'Y'
    OPSFORGE_DEPLOY_SQL_SA_PASSWORD = $env:OPSFORGE_DEPLOY_SQL_SA_PASSWORD
    OPSFORGE_DEPLOY_SQL_APP_PASSWORD = $env:OPSFORGE_DEPLOY_SQL_APP_PASSWORD
}
if ($smoke) {
    $variables.OPSFORGE_DEPLOY_SQL_SA_PASSWORD = 'Sa9-' + [guid]::NewGuid().ToString('N')
    $variables.OPSFORGE_DEPLOY_SQL_APP_PASSWORD = 'Ap9-' + [guid]::NewGuid().ToString('N')
} elseif ($Mode -in 'Stop', 'CiCleanup') {
    $variables.OPSFORGE_DEPLOY_SQL_SA_PASSWORD = 'Sa9-NotUsedForCleanup'
    $variables.OPSFORGE_DEPLOY_SQL_APP_PASSWORD = 'Ap9-NotUsedForCleanup'
}

$previous = @{}
$createdStack = $false
$stage = 'deployment configuration'
$failed = $false
try {
    $sa = $variables.OPSFORGE_DEPLOY_SQL_SA_PASSWORD
    $app = $variables.OPSFORGE_DEPLOY_SQL_APP_PASSWORD
    if ($sa -cnotmatch '\A[A-Za-z0-9_-]{16,128}\z' -or $app -cnotmatch '\A[A-Za-z0-9_-]{16,128}\z' -or $sa -ceq $app) {
        throw 'Set two different deployment SQL passwords, 16–128 ASCII letters, digits, underscores or hyphens.'
    }
    foreach ($key in $variables.Keys) {
        $previous[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $variables[$key])
    }
    if ($Mode -eq 'Stop') {
        docker @compose down
        return
    }
    if ($Mode -eq 'CiCleanup') {
        Remove-VerificationStack
        return
    }

    docker @compose config --quiet
    if ($smoke -and (Test-ProjectResources)) {
        throw 'The verification project already has Docker resources.'
    }

    $stage = 'pull and verify release digests and OCI metadata'
    $ids = @{}
    foreach ($role in 'api', 'web', 'migrate') {
        $ref = $release.Images[$role]
        docker @native pull --platform $release.Platform $ref
        $image = docker @native image inspect --format '{{json .}}' $ref | ConvertFrom-Json -DateKind String -AsHashtable
        $labels = $image.Config.Labels
        if ($ref -cnotin $image.RepoDigests -or "$($image.Os)/$($image.Architecture)" -cne $release.Platform -or
            $labels['org.opencontainers.image.source'] -ne "https://github.com/$Repository" -or
            $labels['org.opencontainers.image.revision'] -cne $release.CommitSha -or
            $labels['org.opencontainers.image.version'] -cne $release.ApplicationVersion -or
            $labels['org.opencontainers.image.created'] -cne $release.BuildTimestampUtc) {
            throw "Registry image identity mismatch for $role."
        }
        $ids[$role] = $image.Id
    }
    $sqlImage = docker @compose config --images sql
    docker @native pull --platform $release.Platform $sqlImage

    $stage = 'start Compose and verify SQL, migrations and running image IDs'
    if ($marker) { [IO.File]::WriteAllText($marker, $projectName) }
    $createdStack = $true
    docker @compose up -d --no-build --pull never --wait --wait-timeout 240
    $sql = docker @compose ps -aq sql
    if ((docker @native inspect --format '{{.State.Health.Status}}' $sql) -cne 'healthy') {
        throw 'SQL health check did not pass.'
    }
    foreach ($role in 'api', 'web', 'migrate') {
        $container = docker @compose ps -aq $role
        $identity = docker @native inspect --format '{{.Image}} {{.Config.Image}}' $container
        if ($identity -cne "$($ids[$role]) $($release.Images[$role])") {
            throw "Deployed image identity differs from the verified image for $role."
        }
        if ($role -eq 'migrate' -and (docker @native inspect --format '{{.State.Status}}/{{.State.ExitCode}}' $container) -cne 'exited/0') {
            throw 'Initial database migration did not exit successfully.'
        }
    }

    if ($smoke) {
        $stage = 'deployment smoke checks'
        Test-ReleaseSmoke
    }
} catch {
    $failed = $true
    if ($createdStack) {
        try {
            docker @compose ps -a --format '{{.Service}} {{.State}} {{.Health}} {{.ExitCode}}'
        } catch {
            Write-Warning 'Could not collect Compose state.'
        }
    }
    throw "OpsForge $projectName failed during $stage. $($_.Exception.Message)"
} finally {
    try {
        if ($smoke -and $createdStack) {
            Remove-VerificationStack
        }
    } catch {
        if (!$failed) { throw 'Verification passed, but isolated deployment cleanup failed.' }
        Write-Warning 'Isolated deployment cleanup failed.'
    } finally {
        foreach ($key in $previous.Keys) { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
        Remove-Item -LiteralPath $envFile
    }
}

if ($smoke) {
    "Verified release $($release.CommitSha), run $($release.RunId)/$($release.RunAttempt). Temporary project removed."
} else {
    "Deployed release $($release.CommitSha) to http://127.0.0.1:$Port in $projectName."
}
