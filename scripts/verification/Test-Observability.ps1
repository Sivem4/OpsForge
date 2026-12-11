#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][switch]$AcceptSqlEula,
    [ValidateRange(1024, 65535)][int]$WebPort = 18091,
    [ValidateRange(1024, 65535)][int]$GrafanaPort = 13001,
    [ValidateRange(1024, 65535)][int]$JaegerPort = 16687
)

$ErrorActionPreference = 'Stop'
if (!$AcceptSqlEula) { throw 'Accept the SQL Server Developer license before running the exercise.' }
if (@(@($WebPort, $GrafanaPort, $JaegerPort) | Select-Object -Unique).Count -ne 3) { throw 'Use three distinct loopback ports.' }
$context = (& docker context show)
if ($LASTEXITCODE -ne 0) { throw 'Docker context lookup failed.' }
$dockerEndpoint = (& docker context inspect $context --format '{{.Endpoints.docker.Host}}')
if ($LASTEXITCODE -ne 0 -or $dockerEndpoint -cnotmatch '^(unix|npipe)://') { throw 'Use a local Docker Engine.' }
if ((& docker --context $context info --format '{{.OSType}}/{{.Architecture}}') -cnotmatch '^linux/(amd64|x86_64)$' -or
    $LASTEXITCODE -ne 0) { throw 'A local Linux amd64 Docker Engine is required.' }

$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$project = "opsforge-observe-$([guid]::NewGuid().ToString('N'))"
$compose = @('--context', $context, 'compose', '--project-name', $project,
    '-f', (Join-Path $root 'compose.yaml'), '-f', (Join-Path $root 'compose.observability.yaml'))
$password = "Grafana!$([guid]::NewGuid().ToString('N'))"
$variables = @{
    OPSFORGE_SQL_ACCEPT_EULA = 'Y'
    OPSFORGE_SQL_SA_PASSWORD = 'Sa9-' + [guid]::NewGuid().ToString('N')
    OPSFORGE_SQL_APP_PASSWORD = 'Ap9-' + [guid]::NewGuid().ToString('N')
    OPSFORGE_GRAFANA_ADMIN_PASSWORD = $password
    OPSFORGE_GRAFANA_PORT = "$GrafanaPort"
    OPSFORGE_JAEGER_PORT = "$JaegerPort"
    OPSFORGE_WEB_PORT = "$WebPort"
}
$previous = @{}
$started = $false

function Invoke-Compose {
    & docker @compose @args
    if ($LASTEXITCODE -ne 0) { throw "Compose command failed (exit $LASTEXITCODE)." }
}

function Read-Local([string]$Uri, [hashtable]$Options = @{}) {
    Invoke-WebRequest -Uri $Uri -NoProxy -MaximumRedirection 0 -ConnectionTimeoutSeconds 10 -OperationTimeoutSeconds 15 -SkipHttpErrorCheck @Options
}

function Assert-Status($Response, [int]$Status) {
    if ($Response.StatusCode -ne $Status) { throw "Expected HTTP $Status, received $($Response.StatusCode)." }
}

function Read-Json($Response) {
    $body = if ($Response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Response.Content) } else { $Response.Content }
    ConvertFrom-Json -InputObject $body
}

function Wait-Until([string]$Description, [scriptblock]$Condition) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try { if (& $Condition) { return } } catch [System.Net.Http.HttpRequestException] {}
        Start-Sleep -Seconds 2
    } while ($clock.Elapsed.TotalSeconds -lt 90)
    throw "Deadline exceeded checking $Description."
}

function Wait-CollectorReceiver {
    # Probe the same OTLP path from the API container without sending a span.
    $probe = @'
if timeout 3 /bin/bash -c '
    exec 3<>/dev/tcp/collector/4318 || exit
    printf "POST /v1/traces HTTP/1.1\r\nHost: collector\r\nContent-Type: application/x-protobuf\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" >&3 || exit
    IFS= read -r status <&3 && [[ "$status" == "HTTP/1.1 200 "* ]]
' 2>/dev/null; then
    printf "ready\n"
fi
'@
    Wait-Until 'Collector OTLP trace receiver' {
        return (Invoke-Compose exec -T api /bin/bash -ec $probe) -ceq 'ready'
    }
}

function Assert-CorrelatedTrace([string]$IncidentPath) {
    Wait-CollectorReceiver
    $traceId = [guid]::NewGuid().ToString('N')
    $parentId = [guid]::NewGuid().ToString('N').Substring(0, 16)
    Assert-Status (Read-Local "$web$IncidentPath" @{
        Headers = @{ traceparent = "00-$traceId-$parentId-01" }
    }) 200
    $entries = @(Invoke-Compose logs --no-color --no-log-prefix api | ForEach-Object {
        ConvertFrom-Json -InputObject $_ -AsHashtable
    })
    $request = @($entries | Where-Object {
        $_.TraceId -ceq $traceId -and $_.Properties.Route -eq '/api/incidents/{id:int:min(1)}'
    })
    if ($request.Count -ne 1 -or $request[0].Properties.StatusCode -ne 200) { throw 'Correlated JSON request log is missing.' }
    $spanId = $request[0].SpanId
    Wait-Until 'Jaeger parent and SQL child spans' {
        $response = Read-Local "http://127.0.0.1:$JaegerPort/api/traces/$traceId"
        if ($response.StatusCode -eq 404) { return $false }
        Assert-Status $response 200
        $spans = @((Read-Json $response).data.spans)
        $server = @($spans | Where-Object spanID -CEQ $spanId)
        return $server.Count -eq 1 -and [bool]($spans | Where-Object {
            $_.operationName -ceq 'SQL command' -and $_.references.spanID -ccontains $spanId
        })
    }
    Write-Host "Verified request log and SQL child span for trace $traceId."
}

function Assert-PrometheusResult([string]$Query) {
    Wait-Until "Prometheus result for $Query" {
        $encoded = [uri]::EscapeDataString($Query)
        $response = Read-Local "${prometheus}?query=$encoded" @{ Headers = $grafanaHeaders }
        if ($response.StatusCode -in 404, 502, 503) { return $false }
        Assert-Status $response 200
        $value = (Read-Json $response).data.result
        return $value.Count -eq 1 -and [double]$value[0].value[1] -gt 0
    }
}

try {
    foreach ($entry in $variables.GetEnumerator()) {
        $previous[$entry.Key] = [Environment]::GetEnvironmentVariable($entry.Key)
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value)
    }
    $web = "http://127.0.0.1:$WebPort"
    Invoke-Compose config --quiet
    $volumes = & docker --context $context volume ls --quiet --filter "label=com.docker.compose.project=$project"
    if ($LASTEXITCODE -ne 0 -or $volumes -or (Invoke-Compose ps --all --quiet)) {
        throw 'Exercise project already owns Docker resources.'
    }
    $started = $true
    Invoke-Compose up --build --wait --wait-timeout 240
    Assert-Status (Read-Local "$web/health/live") 200
    Wait-Until 'initial readiness' { (Read-Local "$web/health/ready").StatusCode -eq 200 }
    $private = 'synthetic-private-diagnostic-description'
    $create = Read-Local "$web/api/incidents" @{
        Method = 'Post'; ContentType = 'application/json'
        Body = (@{ title = 'Observability exercise'; description = $private; status = 'open' } | ConvertTo-Json -Compress)
    }
    Assert-Status $create 201
    $incident = Read-Json $create
    $incidentPath = "/api/incidents/$($incident.id)"
    foreach ($iteration in 1..24) {
        Assert-Status (Read-Local "$web/api/version") 200
        Start-Sleep -Milliseconds 250
    }
    Assert-CorrelatedTrace $incidentPath

    $auth = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$password"))
    $grafana = "http://127.0.0.1:$GrafanaPort"
    $grafanaHeaders = @{ Authorization = "Basic $auth" }
    Wait-Until 'Grafana dashboard provisioning' {
        $result = Read-Local "$grafana/api/dashboards/uid/opsforge-diagnostics" @{ Headers = $grafanaHeaders }
        if ($result.StatusCode -eq 404) { return $false }
        Assert-Status $result 200
        return (Read-Json $result).dashboard.panels.Count -eq 10
    }
    $prometheus = "$grafana/api/datasources/proxy/uid/opsforge-prometheus/api/v1/query"
    foreach ($query in 'sum(http_server_request_duration_seconds_count{http_route=~"/?api/.*"})',
        'sum(http_server_request_duration_seconds_bucket{http_route=~"/?api/.*",le="+Inf"})',
        'sum(db_client_operation_duration_seconds_count)', 'sum(dotnet_process_memory_working_set_bytes)',
        'sum(opsforge_readiness_checks_total{outcome="healthy"})') {
        Assert-PrometheusResult $query
    }

    Invoke-Compose stop --timeout 10 sql
    Assert-Status (Read-Local "$web/health/live") 200
    Wait-Until 'SQL outage readiness' { (Read-Local "$web/health/ready").StatusCode -eq 503 }
    Assert-PrometheusResult 'sum(opsforge_readiness_checks_total{outcome="unhealthy"})'
    # Read the API directly within its container to separate its response from Nginx's proxy timeout.
    $internal = @'
exec 3<>/dev/tcp/127.0.0.1/8080
printf 'GET /api/incidents HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3
timeout 45 cat <&3
'@
    $response = (Invoke-Compose exec -T api /bin/bash -ec $internal) -join "`n"
    $parts = $response -split '\r?\n\r?\n', 2
    if ($parts.Count -ne 2 -or $parts[0] -cnotmatch '^HTTP/1\.[01] 500') { throw 'Expected an API HTTP 500.' }
    $problem = ConvertFrom-Json -InputObject $parts[1]
    if ($problem.title -cne 'An unexpected error occurred.' -or !$problem.traceId -or $problem.detail) {
        throw 'Unexpected SQL outage problem response.'
    }
    $apiLogs = (Invoke-Compose logs --no-color --no-log-prefix api) -join "`n"
    $nginxLogs = (Invoke-Compose logs --no-color --no-log-prefix web) -join "`n"
    if ($apiLogs -notmatch [regex]::Escape($problem.traceId) -or "$apiLogs$nginxLogs" -match [regex]::Escape($private)) {
        throw 'Unexpected correlation or private data in the logs.'
    }
    Invoke-Compose start sql
    Wait-Until 'recovered SQL readiness' { (Read-Local "$web/health/ready").StatusCode -eq 200 }
    $preserved = Read-Local "$web$incidentPath"
    Assert-Status $preserved 200
    $same = Read-Json $preserved
    if ($same.id -ne $incident.id -or $same.description -cne $private) { throw 'The exercise incident changed.' }

    Invoke-Compose stop --timeout 10 collector
    Assert-Status (Read-Local "$web/health/live") 200
    Assert-Status (Read-Local "$web/health/ready") 200
    Assert-Status (Read-Local "$web$incidentPath") 200
    Invoke-Compose start collector
    Assert-CorrelatedTrace $incidentPath
    Write-Host 'PASS: request/SQL correlation, metrics, SQL recovery with preserved data, and Collector outage/recovery.'
}
finally {
    try {
        if ($started) { Invoke-Compose down --volumes --timeout 15 }
    }
    finally {
        foreach ($key in $previous.Keys) {
            [Environment]::SetEnvironmentVariable($key, $previous[$key])
        }
    }
}
