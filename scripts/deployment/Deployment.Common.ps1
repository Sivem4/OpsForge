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

function Assert-ReleaseHttp($Release) {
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
    if ($version.version -cne $Release.ApplicationVersion -or $version.commitSha -cne $Release.CommitSha -or
        $version.buildTimestampUtc -cne $Release.BuildTimestampUtc) {
        throw 'Proxied API release metadata does not match the manifest.'
    }
    $index = Invoke-ReleaseRequest '/'
    $asset = [regex]::Match($index.Content, '<script\b[^>]*\bsrc="(/assets/[A-Za-z0-9_-]+\.js)"')
    if ($index.Content -cnotmatch '<title>OpsForge</title>' -or !$asset.Success) { throw 'OpsForge web application entry is missing.' }
    $javascript = Invoke-ReleaseRequest $asset.Groups[1].Value
    if (!$javascript.RawContentLength -or $javascript.Headers['Content-Type'] -notmatch 'javascript') {
        throw 'Frontend JavaScript is missing.'
    }
}

function Get-ReleaseImageIds($Release, [scriptblock]$Docker = { docker @args }) {
    $ids = @{}
    foreach ($role in 'api', 'web', 'migrate') {
        $ref = $Release.Images[$role]
        & $Docker @native pull --platform $Release.Platform $ref | Out-Host
        $image = & $Docker @native image inspect --format '{{json .}}' $ref | ConvertFrom-Json -DateKind String -AsHashtable
        $labels = $image.Config.Labels
        if ($ref -cnotin $image.RepoDigests -or "$($image.Os)/$($image.Architecture)" -cne $Release.Platform -or
            $labels['org.opencontainers.image.source'] -ne "https://github.com/$Repository" -or
            $labels['org.opencontainers.image.revision'] -cne $Release.CommitSha -or
            $labels['org.opencontainers.image.version'] -cne $Release.ApplicationVersion -or
            $labels['org.opencontainers.image.created'] -cne $Release.BuildTimestampUtc) {
            throw "Registry image identity mismatch for $role."
        }
        $ids[$role] = $image.Id
    }
    $ids
}

function Assert-ReleaseContainerImage($Container, $Id, $Reference, $Role, [scriptblock]$Docker = { docker @args }) {
    $identity = & $Docker @native inspect --format '{{.Image}} {{.Config.Image}}' $Container
    if ($identity -cne "$Id $Reference") {
        throw [IO.InvalidDataException]::new("Container image identity mismatch for $Role.")
    }
}
