[CmdletBinding(DefaultParameterSetName = 'Verify')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')]
    [ValidateNotNullOrEmpty()]
    [string]$FrontendImage,

    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')]
    [ValidateNotNullOrEmpty()]
    [string]$ApiImage,

    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')]
    [ValidatePattern('\Asha256:[0-9a-f]{64}\z', Options = [Text.RegularExpressions.RegexOptions]::None)]
    [string]$ExpectedFrontendImageId,

    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')]
    [ValidatePattern('\Asha256:[0-9a-f]{64}\z', Options = [Text.RegularExpressions.RegexOptions]::None)]
    [string]$ExpectedApiImageId,

    [Parameter(ParameterSetName = 'Verify')]
    [ValidateNotNullOrEmpty()]
    [string]$ExpectedApiVersion = '0.1.0',

    [Parameter(ParameterSetName = 'Verify')]
    [ValidatePattern('\A[0-9a-f]{40}\z', Options = [Text.RegularExpressions.RegexOptions]::None)]
    [string]$ExpectedCommitSha,

    [Parameter(ParameterSetName = 'Verify')]
    [ValidateScript({
        $parsed = [datetime]::MinValue
        $_ -cmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z' -and
            [datetime]::TryParseExact($_, "yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$parsed)
    })]
    [string]$ExpectedBuildTimestampUtc,

    [Parameter(ParameterSetName = 'Verify')]
    [string]$Subnet = '172.30.24.0/28',

    [Parameter(ParameterSetName = 'Verify')]
    [string]$Gateway = '172.30.24.1',

    [Parameter(ParameterSetName = 'Verify')]
    [string]$FrontendAddress = '172.30.24.2',

    [Parameter(ParameterSetName = 'Verify')]
    [string]$ApiAAddress = '172.30.24.3',

    [Parameter(ParameterSetName = 'Verify')]
    [string]$ApiBAddress = '172.30.24.4',

    [Parameter(ParameterSetName = 'Verify')]
    [ValidateRange(1, 65535)]
    [int]$HostPort = 18082,

    [Parameter(ParameterSetName = 'Verify')]
    [ValidatePattern('\A[0-9]+\.[0-9]+\.[0-9]+\z')]
    [string]$ExpectedNginxVersion = '1.30.9',

    [Parameter(Mandatory = $true, ParameterSetName = 'Recover')]
    [ValidateNotNullOrEmpty()]
    [string]$RecoverFrom
)

$ErrorActionPreference = 'Stop'

function New-OpsHttpClient {
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $client = $null
    try {
        $handler.UseProxy = $false
        $handler.AllowAutoRedirect = $false
        $client = [Net.Http.HttpClient]::new($handler, $true)
        $client.Timeout = [Threading.Timeout]::InfiniteTimeSpan
        $client
    } catch {
        if ($null -ne $client) { $client.Dispose() }
        else { $handler.Dispose() }
        throw
    }
}

function New-OpsEvidenceDirectory([string]$InvocationKey) {
    $path = Join-Path ([IO.Path]::GetTempPath()) "opsforge-phase2b-$InvocationKey"
    (New-Item -ItemType Directory -Path $path -ErrorAction Stop).FullName
}

function New-OpsRun([string]$InvocationKey) {
    $networkName = "opsforge-phase2b-$InvocationKey"
    [pscustomobject]@{
        Key = $InvocationKey
        Context = $context
        Network = $networkName
        Web = "$networkName-web"
        ApiA = "$networkName-api-a"
        ApiB = "$networkName-api-b"
        Subnet = $Subnet
        Gateway = $Gateway
        WebIp = $FrontendAddress
        ApiAIp = $ApiAAddress
        ApiBIp = $ApiBAddress
        HostPort = $HostPort
        NetworkId = $null
        WebId = $null
        ApiAId = $null
        ApiBId = $null
        WebImageId = $null
        ApiImageId = $null
    }
}

function Get-OpsFailureEvidence([string]$Stage, [Management.Automation.ErrorRecord]$Record) {
    [pscustomobject]@{
        stage = $Stage
        kind = Get-OpsFailureKind $Record.Exception
        message = $Record.Exception.Message
        exception = $Record.Exception.ToString()
        scriptStackTrace = $Record.ScriptStackTrace
        errorId = $Record.FullyQualifiedErrorId
    }
}

function Invoke-OpsDocker {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    & docker.exe --context $context @args
    if ($LASTEXITCODE -ne 0) { throw "Docker $($args[0]) failed with exit code $LASTEXITCODE." }
}

function Write-OpsEvidence([string]$File, $Value) {
    $json = ConvertTo-Json -InputObject $Value -Depth 10
    [IO.File]::WriteAllText((Join-Path $evidence $File), $json + [Environment]::NewLine,
        [Text.UTF8Encoding]::new($false))
}

function Assert-Ops([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Get-OpsKeys($Object) {
    if ($null -eq $Object) { return }
    if ($Object -is [Collections.IDictionary]) { return $Object.Keys }
    if ($Object -is [array]) {
        Assert-Ops ($Object.Count -eq 0) 'Unexpected array in Docker object inspection.'
        return
    }
    foreach ($property in $Object.PSObject.Properties) { $property.Name }
}

function Confirm-OpsRun {
    Assert-Ops ($run.Context -ceq $context -and $run.Key -cmatch '^[a-f0-9]{32}$' -and
        $label -ceq "org.opsforge.phase2b.run=$($run.Key)" -and
        $run.Network -ceq "opsforge-phase2b-$($run.Key)" -and
        $run.Web -ceq "$($run.Network)-web" -and $run.ApiA -ceq "$($run.Network)-api-a" -and
        $run.ApiB -ceq "$($run.Network)-api-b") 'Unexpected experiment identity or Docker context.'
}

function Get-OpsOwnedContainer([string]$Role) {
    Confirm-OpsRun
    Assert-Ops ($Role -cin @('Web', 'ApiA', 'ApiB')) 'Unknown experiment role.'
    $name = $run.PSObject.Properties[$Role].Value
    $knownId = $run.PSObject.Properties[$Role + 'Id'].Value
    $entries = @(Invoke-OpsDocker container ls -a --no-trunc --filter "label=$label" `
        --format '{{.ID}}|{{.Names}}' | Where-Object { ($_ -split '\|', 2)[1] -ceq $name })
    if ($entries.Count -eq 0) { return }
    Assert-Ops ($entries.Count -eq 1) "Multiple containers match $name."
    $id = ($entries[0] -split '\|', 2)[0]
    $item = Invoke-OpsDocker container inspect --format '{{json .}}' $id | ConvertFrom-Json
    $expectedImage = if ($Role -ceq 'Web') { $run.WebImageId } else { $run.ApiImageId }
    Assert-Ops ($id -cmatch '^[a-f0-9]{64}$' -and (!$knownId -or $id -ceq $knownId) -and
        $item.Id -ceq $id -and $item.Name -ceq "/$name" -and $item.Image -ceq $expectedImage -and
        $item.Config.Labels.'org.opsforge.phase2b.run' -ceq $run.Key) 'Container ownership mismatch.'
    $item
}

function Get-OpsOwnedNetwork {
    Confirm-OpsRun
    $entries = @(Invoke-OpsDocker network ls --no-trunc --filter "label=$label" `
        --format '{{.ID}}|{{.Name}}' | Where-Object { ($_ -split '\|', 2)[1] -ceq $run.Network })
    if ($entries.Count -eq 0) { return }
    Assert-Ops ($entries.Count -eq 1) 'Multiple networks match the experiment.'
    $id = ($entries[0] -split '\|', 2)[0]
    $item = Invoke-OpsDocker network inspect --format '{{json .}}' $id | ConvertFrom-Json
    Assert-Ops ($id -cmatch '^[a-f0-9]{64}$' -and (!$run.NetworkId -or $id -ceq $run.NetworkId) -and
        $item.Id -ceq $id -and $item.Name -ceq $run.Network -and $item.Driver -eq 'bridge' -and
        $item.Labels.'org.opsforge.phase2b.run' -ceq $run.Key) 'Network ownership mismatch.'
    $item
}

function Confirm-OpsNetworkMembers([string[]]$ExpectedIds) {
    $network = Get-OpsOwnedNetwork
    Assert-Ops ($null -ne $network) 'Experiment network disappeared.'
    $actualIds = @(Get-OpsKeys $network.Containers | Sort-Object)
    Assert-Ops (($actualIds -join ',') -ceq (($ExpectedIds | Sort-Object) -join ',')) 'Network membership differs from the experiment.'
}

function Save-OpsLogs([string]$Id, [string]$LogPath) {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $lines = @(& docker.exe --context $context logs --tail 100 $Id 2>&1)
    $logExit = $LASTEXITCODE
    $textLines = [string[]]@($lines | ForEach-Object { [string]$_ })
    [IO.File]::WriteAllLines($LogPath, $textLines)
    if ($logExit -ne 0) { throw "Docker logs failed with exit code $logExit. Container retained." }
}

function Remove-OpsOwnedContainer([string]$Role) {
    $item = Get-OpsOwnedContainer $Role
    if ($null -eq $item) { return 'absent' }
    $id = $item.Id
    $run.PSObject.Properties[$Role + 'Id'].Value = $id
    Write-OpsEvidence 'run.json' $run
    $stopFailure = $null
    if ($item.State.Running) {
        try { Invoke-OpsDocker stop --time 10 $id | Out-Null }
        catch { $stopFailure = $_ }
    }
    $item = Get-OpsOwnedContainer $Role
    Assert-Ops ($null -ne $item -and $item.Id -ceq $id) 'Could not verify the stopped container.'

    Write-OpsEvidence "$Role-exit.json" ([pscustomobject]@{
        id = $id; name = $item.Name; status = $item.State.Status; running = $item.State.Running
        exitCode = $item.State.ExitCode; oomKilled = $item.State.OOMKilled; error = $item.State.Error
        startedAt = $item.State.StartedAt; finishedAt = $item.State.FinishedAt
    })
    Save-OpsLogs $id (Join-Path $evidence "$Role.log")
    if ($stopFailure) { throw $stopFailure }
    if ($item.State.Status -ceq 'created' -and !$item.State.Running) {
        Invoke-OpsDocker container rm $id | Out-Null
        return 'removed-without-starting'
    }
    Assert-Ops ($item.State.Status -ceq 'exited' -and !$item.State.Running -and
        $item.State.ExitCode -eq 0 -and $item.State.OOMKilled -eq $false) 'Abnormal exit. Container retained with its logs.'
    Invoke-OpsDocker container rm $id | Out-Null
    'removed-after-clean-exit'
}

function Complete-OpsExperiment([string]$Verification) {
    Confirm-OpsRun
    $outcome = [ordered]@{ verification = $Verification; status = 'complete'; containers = [ordered]@{}; network = 'absent'; errors = @() }
    foreach ($role in @('Web', 'ApiB', 'ApiA')) {
        try { $outcome.containers[$role] = Remove-OpsOwnedContainer $role }
        catch {
            $outcome.containers[$role] = 'failed'
            $outcome.errors += "$role - $($_.Exception.Message)"
        }
    }
    try {
        $network = Get-OpsOwnedNetwork
        if ($null -ne $network) {
            $run.NetworkId = $network.Id
            Write-OpsEvidence 'run.json' $run
            Assert-Ops (@(Get-OpsKeys $network.Containers).Count -eq 0) 'Experiment network still has attached containers. It was retained.'
            Invoke-OpsDocker network rm $network.Id | Out-Null
            $outcome.network = 'removed'
        }
    } catch {
        $outcome.network = 'failed'
        $outcome.errors += $_.Exception.Message
    }
    if ($outcome.errors.Count -gt 0) { $outcome.status = 'incomplete' }
    $outcome.passed = $Verification -ceq 'passed' -and $outcome.status -ceq 'complete' -and
        $outcome.containers.Web -ceq 'removed-after-clean-exit' -and
        $outcome.containers.ApiB -ceq 'removed-after-clean-exit' -and $outcome.network -ceq 'removed'
    Write-OpsEvidence 'cleanup.json' $outcome
    $outcome
}

function Start-OpsContainer([string]$Role, [string[]]$Options) {
    Confirm-OpsRun
    $name = $run.PSObject.Properties[$Role].Value
    $imageId = if ($Role -ceq 'Web') { $run.WebImageId } else { $run.ApiImageId }
    $id = Invoke-OpsDocker run --detach --pull=never --name $name --label $label --network $run.Network `
        --cap-drop ALL --security-opt 'no-new-privileges=true' @Options $imageId
    Assert-Ops ($id -is [string] -and $id -cmatch '^[a-f0-9]{64}$') "Docker did not return one ID for $name."
    $run.PSObject.Properties[$Role + 'Id'].Value = $id
    Write-OpsEvidence 'run.json' $run
    $item = Get-OpsOwnedContainer $Role
    Assert-Ops ($null -ne $item -and $item.Id -ceq $id) "Could not verify the new $Role container."
    $item
}

function Start-OpsApi([string]$Role, [string]$Address) {
    $sql = 'Server=tcp:127.0.0.1,1;Database=OpsForge_Phase2B_Smoke;User ID=local_placeholder;Password=synthetic_not_a_secret;Encrypt=True'
    $item = Start-OpsContainer $Role @('--network-alias', 'opsforge-api', '--ip', $Address,
        '--env', "ConnectionStrings__OpsForge=$sql", '--env', 'OpsForge__Health__ReadinessTimeoutSeconds=3')
    $attached = $item.NetworkSettings.Networks.PSObject.Properties[$run.Network].Value
    Assert-Ops (!$item.HostConfig.PublishAllPorts -and @(Get-OpsKeys $item.HostConfig.PortBindings).Count -eq 0 -and
        $attached.IPAddress -ceq $Address -and $attached.Aliases -ccontains 'opsforge-api') 'Unexpected API address, alias or host publication.'
    Write-OpsEvidence "$Role-network.json" ([pscustomobject]@{
        id = $item.Id; ip = $attached.IPAddress; aliases = $attached.Aliases; hostPortPublished = $false
    })
    $item
}

function Get-OpsFrontendIdentity {
    $web = Get-OpsOwnedContainer 'Web'
    Assert-Ops ($null -ne $web -and $web.State.Running) 'The frontend container is not running.'
    [pscustomobject]@{ id = $web.Id; startedAt = $web.State.StartedAt; restartCount = $web.RestartCount }
}

function Get-OpsFailureKind([Exception]$Failure) {
    $kind = 'unexpected'
    for ($cause = $Failure; $null -ne $cause; $cause = $cause.InnerException) {
        if ($cause -is [ObjectDisposedException]) { return 'http-client-lifecycle' }
        if ($kind -eq 'unexpected') {
            if ($cause -is [OperationCanceledException] -or $cause -is [TimeoutException]) { $kind = 'timeout' }
            elseif ($cause -is [Net.Sockets.SocketException] -and
                $cause.SocketErrorCode -eq [Net.Sockets.SocketError]::ConnectionRefused) { $kind = 'refused' }
        }
    }
    $kind
}

function Read-OpsHttp([string]$Path, [string]$Header, [string]$HeaderValue,
    [Threading.CancellationToken]$Token = [Threading.CancellationToken]::None) {
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, "$url$Path")
    $deadline = [Threading.CancellationTokenSource]::CreateLinkedTokenSource($Token, [Threading.CancellationToken]::None)
    $reply = $null
    try {
        $deadline.CancelAfter($requestBudget)
        if ($Header -and !$request.Headers.TryAddWithoutValidation($Header, $HeaderValue)) {
            throw "Could not set $Header on GET $Path."
        }
        try {
            $reply = $client.SendAsync($request, [Net.Http.HttpCompletionOption]::ResponseContentRead,
                $deadline.Token).GetAwaiter().GetResult()
        } catch {
            $kind = Get-OpsFailureKind $_.Exception
            if ($kind -ceq 'http-client-lifecycle') {
                throw [InvalidOperationException]::new("Local HTTP test-harness lifecycle error on GET $Path (disposed HTTP resource).", $_.Exception)
            }
            if ($Token.IsCancellationRequested) { throw "Overall polling deadline expired during GET $Path." }
            if ($deadline.IsCancellationRequested -or $kind -ceq 'timeout') {
                throw "GET $Path exceeded the 24-second observation budget. No proxy status was observed."
            }
            if ($kind -ceq 'refused') { throw }
            throw [InvalidOperationException]::new("Unexpected transport failure on GET $Path.", $_.Exception)
        }
        $mediaType = $null
        $modified = $null
        $body = ''
        if ($null -ne $reply.Content) {
            $mediaType = [string]$reply.Content.Headers.ContentType.MediaType
            if ($reply.Content.Headers.LastModified) {
                $modified = $reply.Content.Headers.LastModified.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
            }
            $body = $reply.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        }
        [pscustomobject]@{
            code = [int]$reply.StatusCode; type = $mediaType; cache = [string]$reply.Headers.CacheControl
            etag = [string]$reply.Headers.ETag; lastModified = $modified; body = $body
        }
    } finally {
        if ($null -ne $reply) { $reply.Dispose() }
        $deadline.Dispose()
        $request.Dispose()
    }
}

function Save-OpsHttp([string]$Stage, [string]$Path, $Reply, [switch]$IncludeBody) {
    $entry = [ordered]@{
        stage = $Stage; path = $Path; status = $Reply.code; type = $Reply.type
        cache = $Reply.cache; etag = $Reply.etag; lastModified = $Reply.lastModified
    }
    if ($IncludeBody) { $entry.body = $Reply.body }
    $httpRecords.Add([pscustomobject]$entry)
    Write-OpsEvidence 'http.json' @($httpRecords.ToArray())
}

function Test-OpsCache([string]$Cache, [string[]]$Required) {
    $directives = @($Cache -split ',' | ForEach-Object { $_.Trim() })
    foreach ($directive in $Required) {
        if ($directives -notcontains $directive) { return $false }
    }
    $true
}

function Confirm-OpsGateway([string]$Stage, [string]$Path, $Reply) {
    Save-OpsHttp $Stage $Path $Reply
    Assert-Ops ($Reply.code -in @(502, 504) -and (Test-OpsCache $Reply.cache 'no-store')) `
        "$Stage expected 502/504 with no-store on $Path. Observed HTTP $($Reply.code), cache '$($Reply.cache)'."
}

function Wait-OpsHttp([string]$Stage, [string]$Path, [switch]$RetryRefusal, [switch]$RetryGateway) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $deadline = [Threading.CancellationTokenSource]::new($pollBudget)
    $last = 'no response'
    try {
        while (($pollBudget - $clock.Elapsed) -ge $requestBudget -and !$deadline.IsCancellationRequested) {
            $reply = $null
            try { $reply = Read-OpsHttp $Path -Token $deadline.Token }
            catch {
                if (!$RetryRefusal -or (Get-OpsFailureKind $_.Exception) -cne 'refused') { throw }
                $last = 'connection refused'
            }
            if ($reply) {
                $last = "HTTP $($reply.code)"
                if ($reply.code -eq 200 -and $clock.Elapsed -lt $pollBudget -and !$deadline.IsCancellationRequested) {
                    return $reply
                }
                if (!$RetryGateway -or $reply.code -notin @(502, 504)) {
                    Save-OpsHttp "$Stage-unexpected" $Path $reply
                    throw "$Stage received unexpected HTTP $($reply.code) for $Path."
                }
                Confirm-OpsGateway "$Stage-retry" $Path $reply
            }

            $remaining = $pollBudget - $clock.Elapsed - $requestBudget
            if ($remaining.TotalMilliseconds -le 0 -or $deadline.IsCancellationRequested) { break }
            $delay = [int][Math]::Min(300, [Math]::Floor($remaining.TotalMilliseconds))
            if ($delay -le 0) { break }
            [Threading.Tasks.Task]::Delay($delay, $deadline.Token).GetAwaiter().GetResult()
        }
        throw "$Stage did not observe HTTP 200 on $Path with a full attempt budget. Last result: $last."
    } finally { $deadline.Dispose() }
}

function Read-OpsJson($Reply, [string]$Path, [int]$ExpectedCode) {
    Assert-Ops ($Reply.code -eq $ExpectedCode -and $Reply.type -ceq 'application/json' -and
        (Test-OpsCache $Reply.cache 'no-store')) `
        "Unexpected HTTP contract on $Path. Expected $ExpectedCode JSON with no-store, observed $($Reply.code) $($Reply.type) '$($Reply.cache)'."
    try { $data = ConvertFrom-Json -InputObject $Reply.body -ErrorAction Stop }
    catch { throw "Malformed JSON from $Path at HTTP $($Reply.code)." }
    Assert-Ops ($Reply.body.TrimStart().StartsWith('{') -and $data -is [pscustomobject]) "Expected a JSON object from $Path."
    $data
}

function Confirm-OpsReleaseMetadata($Reply, [string]$Stage, $ExpectedRelease) {
    $metadata = Read-OpsJson $Reply '/api/version' 200
    foreach ($field in @('version', 'commitSha', 'buildTimestampUtc')) {
        Assert-Ops ($metadata.PSObject.Properties.Name -ccontains $field) "Missing release metadata field '$field' in $Stage."
    }

    Assert-Ops ($metadata.version -is [string] -and $metadata.version -ceq $ExpectedRelease.version) "Unexpected release version in $Stage."
    $commitMatches = if ($null -eq $ExpectedRelease.commitSha) {
        $null -eq $metadata.commitSha
    } else {
        $metadata.commitSha -is [string] -and $metadata.commitSha -ceq $ExpectedRelease.commitSha
    }
    Assert-Ops $commitMatches "Unexpected release commit SHA in $Stage."

    $timestamp = $metadata.buildTimestampUtc
    $timestampMatches = if ($null -eq $ExpectedRelease.buildTimestampUtc) {
        $null -eq $timestamp
    } else {
        # PowerShell can parse ISO strings into date objects. Also require the exact UTC token on the wire.
        if ($timestamp -is [datetime] -or $timestamp -is [datetimeoffset]) {
            $timestamp = $timestamp.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture)
        }
        $token = '"buildTimestampUtc"\s*:\s*"' + [regex]::Escape($ExpectedRelease.buildTimestampUtc) + '"\s*(?=[,}])'
        $timestamp -is [string] -and $timestamp -ceq $ExpectedRelease.buildTimestampUtc -and $Reply.body -cmatch $token
    }
    Assert-Ops $timestampMatches "Unexpected release build timestamp in $Stage."
}

function Confirm-OpsApiHttp([string]$Stage, $ExpectedRelease) {
    $live = Wait-OpsHttp $Stage '/health/live' -RetryGateway
    Save-OpsHttp $Stage '/health/live' $live -IncludeBody
    Assert-Ops ((Read-OpsJson $live '/health/live' 200).status -ceq 'healthy') "Unexpected liveness status in $Stage."

    $ready = Read-OpsHttp '/health/ready'
    Save-OpsHttp $Stage '/health/ready' $ready -IncludeBody
    Assert-Ops ((Read-OpsJson $ready '/health/ready' 503).status -ceq 'unhealthy') "Unexpected readiness status in $Stage."

    $version = Read-OpsHttp '/api/version'
    Save-OpsHttp $Stage '/api/version' $version -IncludeBody
    Confirm-OpsReleaseMetadata $version $Stage $ExpectedRelease
}

function Get-OpsConditionalHeader($Asset) {
    if ($Asset.etag) { return [pscustomobject]@{ name = 'If-None-Match'; value = $Asset.etag } }
    if ($Asset.lastModified) { return [pscustomobject]@{ name = 'If-Modified-Since'; value = $Asset.lastModified } }
    $null
}

function Confirm-OpsHtml([string]$Stage, [string]$Path, $Reply) {
    Save-OpsHttp $Stage $Path $Reply
    Assert-Ops ($Reply.code -eq 200 -and $Reply.type -ceq 'text/html' -and
        (Test-OpsCache $Reply.cache 'no-cache') -and $Reply.body.Contains('<div id="root"></div>')) `
        "Expected the frontend HTML with no-cache on $Path, observed HTTP $($Reply.code) $($Reply.type) '$($Reply.cache)'."
}

function Confirm-OpsStatic($Page) {
    Confirm-OpsHtml 'frontend-before-api' '/' $Page
    $assetRefs = @([regex]::Matches($Page.body, '(?:src|href)="(/assets/[^"]+\.(?:js|css))"') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    Assert-Ops (@($assetRefs | Where-Object { $_ -match '\.js$' }).Count -gt 0) 'No JavaScript references.'
    $immutable = @('public', 'max-age=31536000', 'immutable')
    $revalidated = $false
    foreach ($path in $assetRefs) {
        $asset = Read-OpsHttp $path
        Save-OpsHttp 'asset' $path $asset
        $type = if ($path -match '\.css$') { '^text/css$' } else { '^(application|text)/javascript$' }
        Assert-Ops ($path -cmatch '^/assets/[^/]+-[A-Za-z0-9_-]{8}\.(?:js|css)$' -and
            $asset.code -eq 200 -and $asset.type -match $type -and
            (Test-OpsCache $asset.cache $immutable)) "Expected a hashed asset with the correct MIME and cache policy on $path."
        if (!$revalidated) {
            $validator = Get-OpsConditionalHeader $asset
            if ($validator) {
                $conditional = Read-OpsHttp $path -Header $validator.name -HeaderValue $validator.value
                Save-OpsHttp "conditional-$($validator.name)" $path $conditional
                Assert-Ops ($conditional.code -eq 304 -and (Test-OpsCache $conditional.cache $immutable)) `
                    "Expected HTTP 304 with immutable cache on $path, observed HTTP $($conditional.code) '$($conditional.cache)'."
                $revalidated = $true
            }
        }
    }
    Assert-Ops $revalidated 'No hashed asset provided an ETag or Last-Modified validator.'
    if (!($assetRefs -match '\.css$')) { Write-Host 'No standalone CSS emitted.' }

    foreach ($path in @('/assets/missing-Abcd1234.js', '/assets/missing-Abcd1234.css', '/missing.js')) {
        $missing = Read-OpsHttp $path
        Save-OpsHttp 'missing-static' $path $missing
        Assert-Ops ($missing.code -eq 404 -and !$missing.body.Contains('<div id="root"></div>')) "Missing asset used the SPA fallback: $path."
        if ($path.StartsWith('/assets/')) {
            Assert-Ops (Test-OpsCache $missing.cache 'no-store') "Missing hashed asset lacked no-store: $path."
        }
    }
    foreach ($path in @('/dashboard-probe', '/apix', '/healthcheck')) {
        $spa = Read-OpsHttp $path
        Confirm-OpsHtml 'spa-fallback' $path $spa
        Assert-Ops ($spa.body -ceq $Page.body) "Fallback body differs from index.html on $path."
    }
}

function Get-OpsProcField([string[]]$Status, [string]$Field) {
    $pattern = '(?m)^' + [regex]::Escape($Field) + ':[ \t]*([^\r\n]*)$'
    $matches = [regex]::Matches(($Status -join "`n"), $pattern)
    if ($matches.Count -eq 1) { $matches[0].Groups[1].Value.Trim() }
}

function Get-OpsProcIdentity([string]$SnapshotPid, [string[]]$Status, [string]$Title) {
    $uid = [regex]::Match([string](Get-OpsProcField $Status 'Uid'), '^\d+\s+(\d+)\s+\d+\s+\d+$')
    $role = if ($Title -cmatch '^nginx:\s+master process(?:\s|$)') { 'master' }
            elseif ($Title -cmatch '^nginx:\s+worker process(?:\s|$)') { 'worker' }
            else { 'unknown' }
    $effectiveUid = if ($uid.Success) { $uid.Groups[1].Value }
    [pscustomobject]@{
        snapshotPid = $SnapshotPid
        pid = Get-OpsProcField $Status 'Pid'
        parentPid = Get-OpsProcField $Status 'PPid'
        name = Get-OpsProcField $Status 'Name'
        effectiveUid = $effectiveUid
        capEff = Get-OpsProcField $Status 'CapEff'
        noNewPrivs = Get-OpsProcField $Status 'NoNewPrivs'
        title = $Title
        role = $role
        status = $Status
    }
}

function Read-OpsProcSnapshot([string[]]$Lines) {
    $text = $Lines -join "`n"
    if (!$text) { return }
    $pattern = '(?ms)^OPSFORGE_PID ([0-9]+)\n(.*?)^OPSFORGE_CMDLINE\n(.*?)^OPSFORGE_END(?:\n|$)'
    $records = [regex]::Matches($text, $pattern)
    Assert-Ops (($records.Value -join '') -ceq $text) 'Malformed proc snapshot: expected complete PID, status and cmdline records. See frontend-runtime-observations.json.'
    foreach ($record in $records) {
        $snapshotPid = $record.Groups[1].Value
        $status = $record.Groups[2].Value.TrimEnd("`n") -split "`n"
        $hex = $record.Groups[3].Value.Trim()
        $title = ''
        if ($hex) {
            Assert-Ops ($hex -match '^[0-9a-f]{2}(?:\s+[0-9a-f]{2})*$') "Invalid cmdline bytes for PID $snapshotPid. See frontend-runtime-observations.json."
            $bytes = [byte[]]@($hex -split '\s+' | ForEach-Object { [Convert]::ToByte($_, 16) })
            $title = [Text.Encoding]::UTF8.GetString($bytes).Split([char]0)[0].TrimEnd()
        }
        Get-OpsProcIdentity $snapshotPid $status $title
    }
}

function New-OpsRuntimeCheck([string]$Name, $Expected, $Observed, [bool]$Passed) {
    [pscustomobject]@{ name = $Name; expected = $Expected; observed = $Observed; passed = $Passed }
}

function Get-OpsRuntimeChecks($Observed, [object[]]$Processes, [string]$HostPort) {
    $bindings = @($Observed.bindings)
    $loopback = $Observed.portKeys.Count -eq 1 -and $bindings.Count -eq 1 -and
        $bindings[0].HostIp -ceq '127.0.0.1' -and $bindings[0].HostPort -ceq $HostPort
    New-OpsRuntimeCheck 'container.hostBinding' "8080/tcp -> 127.0.0.1:$HostPort (only)" `
        ([pscustomobject]@{ portKeys = $Observed.portKeys; bindings = $bindings }) $loopback
    New-OpsRuntimeCheck 'container.configuredUid' '101' $Observed.configuredUid ($Observed.configuredUid -ceq '101')
    New-OpsRuntimeCheck 'container.privileged' $false $Observed.privileged ($Observed.privileged -eq $false)
    New-OpsRuntimeCheck 'container.capDrop' 'contains ALL' $Observed.capDrop ($Observed.capDrop -contains 'ALL')
    New-OpsRuntimeCheck 'container.capAdd' 'none' $Observed.capAdd (@($Observed.capAdd).Count -eq 0)
    New-OpsRuntimeCheck 'container.securityOpt' 'no-new-privileges enabled' $Observed.securityOpt `
        ([bool]($Observed.securityOpt -match '^no-new-privileges[:=]true$'))

    $uid = @($Observed.effectiveUidOutput)
    New-OpsRuntimeCheck 'exec.effectiveUid' '101' $uid ($uid.Count -eq 1 -and $uid[0].Trim() -ceq '101')
    $masterRecords = @($Processes | Where-Object snapshotPid -CEQ '1')
    $masterTitle = if ($masterRecords.Count -eq 1) { $masterRecords[0].title }
    $master = Get-OpsProcIdentity '1' $Observed.pidOneStatus $masterTitle
    New-OpsRuntimeCheck 'pid1.pid' '1' $master.pid ($master.pid -ceq '1')
    New-OpsRuntimeCheck 'pid1.parentPid' '0' $master.parentPid ($master.parentPid -ceq '0')
    New-OpsRuntimeCheck 'pid1.name' 'nginx' $master.name ($master.name -ceq 'nginx')
    New-OpsRuntimeCheck 'pid1.masterCmdline' 'one PID 1 with nginx: master process' `
        @($masterRecords | Select-Object pid, title) ($masterRecords.Count -eq 1 -and $masterRecords[0].pid -ceq '1' -and $master.role -ceq 'master')
    New-OpsRuntimeCheck 'pid1.effectiveUid' '101' $master.effectiveUid ($master.effectiveUid -ceq '101')
    New-OpsRuntimeCheck 'pid1.capEff' 'all zero' $master.capEff ($master.capEff -match '^0+$')
    New-OpsRuntimeCheck 'pid1.noNewPrivs' '1' $master.noNewPrivs ($master.noNewPrivs -ceq '1')

    $workers = @($Processes | Where-Object role -CEQ 'worker')
    New-OpsRuntimeCheck 'nginx.workerCount' 'at least one worker' $workers.Count ($workers.Count -gt 0)
    foreach ($worker in $workers) {
        $name = "worker[$($worker.snapshotPid)]"
        New-OpsRuntimeCheck "$name.pid" "$($worker.snapshotPid) (not PID 1)" $worker.pid `
            ($worker.snapshotPid -cne '1' -and $worker.pid -ceq $worker.snapshotPid)
        New-OpsRuntimeCheck "$name.name" 'nginx' $worker.name ($worker.name -ceq 'nginx')
        New-OpsRuntimeCheck "$name.parentPid" '1' $worker.parentPid ($worker.parentPid -ceq '1')
        New-OpsRuntimeCheck "$name.effectiveUid" '101' $worker.effectiveUid ($worker.effectiveUid -ceq '101')
    }
}

function Confirm-OpsRuntime($Web) {
    $id = $Web.Id
    $port = $Web.NetworkSettings.Ports.PSObject.Properties['8080/tcp']
    $bindings = @()
    if ($null -ne $port -and $null -ne $port.Value) { $bindings = @($port.Value) }
    $observed = [ordered]@{
        id = $id; configuredUid = $Web.Config.User; privileged = $Web.HostConfig.Privileged
        capDrop = @($Web.HostConfig.CapDrop | Where-Object { $null -ne $_ })
        capAdd = @($Web.HostConfig.CapAdd | Where-Object { $null -ne $_ })
        securityOpt = @($Web.HostConfig.SecurityOpt | Where-Object { $null -ne $_ })
        portKeys = @(Get-OpsKeys $Web.NetworkSettings.Ports); bindings = $bindings
        effectiveUidOutput = @(); pidOneStatus = @(); processListing = @()
        processListingCommand = 'ps -o pid,ppid,args'; processListingError = $null
        procSnapshot = @(); processIdentification = @()
    }
    # Keep one shell argument, with no embedded double quotes for Windows PowerShell.
    # Record PID 1 and nginx processes. Do not collect command lines of unrelated processes.
    $scan = @(
        'for proc in /proc/[0-9]*; do',
        'pid=${proc##*/};',
        'if [ $pid != 1 ]; then',
        'IFS= read -r name < $proc/comm || continue;',
        'case $name in nginx) ;; *) continue ;; esac;',
        'fi;',
        ("printf 'OPSFORGE_PID %s\n' " + '$pid;'),
        'cat $proc/status || exit 1;',
        "printf 'OPSFORGE_CMDLINE\n';",
        'od -A n -v -t x1 $proc/cmdline || exit 1;',
        "printf 'OPSFORGE_END\n';",
        'done'
    ) -join ' '
    $procOutput = [Collections.Generic.List[string]]::new()
    try {
        $observed.effectiveUidOutput = @(Invoke-OpsDocker exec $id id -u)
        $observed.pidOneStatus = @(Invoke-OpsDocker exec $id cat /proc/1/status)
        try {
            $observed.processListing = @(Invoke-OpsDocker exec $id ps -o 'pid,ppid,args')
        } catch {
            $observed.processListingError = $_.Exception.ToString()
            $observed.processListingCommand = 'ps'
            try { $observed.processListing = @(Invoke-OpsDocker exec $id ps) }
            catch { $observed.processListingError += [Environment]::NewLine + $_.Exception.ToString() }
        }
        Invoke-OpsDocker exec $id sh -c $scan | ForEach-Object { $procOutput.Add([string]$_) }
    } finally {
        $observed.procSnapshot = $procOutput.ToArray()
        Write-OpsEvidence 'frontend-runtime-observations.json' $observed
    }

    $processes = @(Read-OpsProcSnapshot $observed.procSnapshot)
    $observed.processIdentification = $processes
    Write-OpsEvidence 'frontend-runtime-observations.json' $observed
    $checks = @(Get-OpsRuntimeChecks $observed $processes ([string]$run.HostPort))
    Write-OpsEvidence 'frontend-runtime-checks.json' $checks
    $failures = @($checks | Where-Object { !$_.passed } | ForEach-Object {
        "$($_.name) expected $(ConvertTo-Json -InputObject $_.expected -Compress), observed $(ConvertTo-Json -InputObject $_.observed -Compress)"
    })
    Assert-Ops ($failures.Count -eq 0) ('Frontend runtime identity checks failed: ' + ($failures -join ' | '))

    $effectiveUid = $observed.effectiveUidOutput[0].Trim()
    $pidOne = $observed.pidOneStatus
    $workers = @($processes | Where-Object role -CEQ 'worker')

    $version = Invoke-OpsDocker exec $id sh -c 'nginx -v 2>&1'
    Assert-Ops ($version -ceq "nginx version: nginx/$ExpectedNginxVersion") "Unexpected Nginx version: $version."
    Invoke-OpsDocker exec $id sh -c 'test -w /tmp && ! command -v node && ! command -v npm'
    $config = @(Invoke-OpsDocker exec $id nginx -T)
    [IO.File]::WriteAllLines((Join-Path $evidence 'nginx-effective.conf.txt'), [string[]]$config)
    $configText = $config -join [Environment]::NewLine
    Assert-Ops ($configText -match '(?m)^\s*pid\s+/tmp/nginx\.pid;' -and
        $configText -match '(?m)^\s*listen\s+8080\b' -and
        $configText -match '(?m)^\s*root\s+/srv/opsforge;' -and
        $configText -match '(?m)^\s*server\s+opsforge-api:8080\s+resolve;') 'Unexpected effective Nginx configuration.'
    $tempPaths = @([regex]::Matches($configText, '(?m)^\s*\w+_temp_path\s+(/tmp/[^;\s]+)') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    Assert-Ops ($tempPaths.Count -gt 0) 'Expected Nginx temporary paths under /tmp.'
    foreach ($directory in $tempPaths) { Invoke-OpsDocker exec $id test -w $directory }

    $files = @(Invoke-OpsDocker exec $id find /srv/opsforge -type f)
    $directories = @(Invoke-OpsDocker exec $id find /srv/opsforge -type d)
    Assert-Ops ($files -ccontains '/srv/opsforge/index.html' -and
        ($files -match '^/srv/opsforge/assets/[^/]+\.js$') -and
        !($files -match '/(?:package(?:-lock)?\.json|\.npmrc|\.nvmrc|(?:vite|vitest)\.config\..+|tsconfig.*\.json|nginx\.conf)$|\.(?:ts|tsx|jsx)$') -and
        !($directories -match '/(?:src|node_modules|tests|dist|\.git)$')) 'Unexpected application document root.'
    Write-OpsEvidence 'frontend-runtime.json' ([pscustomobject]@{
        id = $id; uid = $effectiveUid; configuredUid = $Web.Config.User; nginxVersion = $version
        pidOne = @($pidOne -match '^(Uid|CapEff|NoNewPrivs):'); processes = $observed.processListing; workers = $workers
        temporaryDirectories = $tempPaths; nodeAndNpmAbsent = $true; documentFiles = $files; documentDirectories = $directories
        hostPort = $bindings[0]; privileged = $Web.HostConfig.Privileged; capDrop = $Web.HostConfig.CapDrop
        capAdd = $Web.HostConfig.CapAdd; securityOpt = $Web.HostConfig.SecurityOpt
    })
}

function Save-OpsFrontendIdentity([string]$Stage, $Initial) {
    $observed = Get-OpsFrontendIdentity
    Write-OpsEvidence "frontend-$Stage.json" $observed
    Assert-Ops ($observed.id -ceq $Initial.id -and $observed.startedAt -ceq $Initial.startedAt -and
        $observed.restartCount -eq $Initial.restartCount) "Frontend restarted or changed during $Stage."
}

function Confirm-OpsBrowser([string]$Stage, [string]$Instruction) {
    Write-Host "$url - $Instruction"
    $confirmed = (Read-Host 'Type PASS only after checking these observations') -ceq 'PASS'
    $browser[$Stage] = [pscustomobject]@{ ownerConfirmed = $confirmed; expected = $Instruction }
    Write-OpsEvidence 'browser-owner.json' $browser
    Assert-Ops $confirmed "Owner did not confirm the browser observations at $Stage."
}

$client = $null
$evidence = $null
$stage = 'evidence-directory'
$verificationFailure = $null
$disposeFailure = $null
$cleanupFailure = $null
$cleanup = $null

try {
    $invocationKey = [guid]::NewGuid().ToString('N')
    $evidence = New-OpsEvidenceDirectory $invocationKey
    Write-Host "Evidence directory: $evidence"
    Write-OpsEvidence 'invocation.json' ([pscustomobject]@{ key = $invocationKey; mode = $PSCmdlet.ParameterSetName })
    Write-OpsEvidence 'cleanup.json' ([pscustomobject]@{ status = 'not-started'; passed = $false })

    $stage = 'docker-preflight'
    $contextOutput = & docker.exe context show
    if ($LASTEXITCODE -ne 0 -or !$contextOutput) { throw 'Cannot determine Docker context.' }
    $context = $contextOutput.Trim()

    $endpoints = Invoke-OpsDocker context inspect $context --format '{{json .Endpoints}}' | ConvertFrom-Json
    if ($endpoints.docker.Host -notmatch '^npipe:////\./pipe/[^/]+$') {
        throw 'Use the local Docker Desktop context.'
    }
    $engine = Invoke-OpsDocker version --format '{{json .Server}}' | ConvertFrom-Json
    $engineVersion = [regex]::Match($engine.Version, '^\d+\.\d+\.\d+')
    if (!$engineVersion.Success -or [version]($engineVersion.Value) -lt [version]'28.0.0' -or
        $engine.Version -match '(?i)-(rc|beta|alpha)' -or $engine.Os -ne 'linux' -or $engine.Arch -ne 'amd64') {
        throw 'Use a local Linux amd64 Engine at version 28.0.0 or later.'
    }

    if ($PSCmdlet.ParameterSetName -ceq 'Recover') {
        $stage = 'recovery-input'
        $source = (Resolve-Path -LiteralPath $RecoverFrom).ProviderPath
        $run = Get-Content -Raw -LiteralPath (Join-Path $source 'run.json') | ConvertFrom-Json
        $label = "org.opsforge.phase2b.run=$($run.Key)"
        Confirm-OpsRun
        if (Test-Path -LiteralPath (Join-Path $source 'cleanup.json')) {
            $previousCleanup = Get-Content -Raw -LiteralPath (Join-Path $source 'cleanup.json') | ConvertFrom-Json
            Assert-Ops (!$previousCleanup.passed) 'The source run already passed and completed cleanup.'
        }
        Write-OpsEvidence 'run.json' $run
        $stage = 'recovery-cleanup'
        $recovery = Complete-OpsExperiment 'interrupted'
        $recovery | ConvertTo-Json -Depth 6
        Assert-Ops ($recovery.status -ceq 'complete') 'Recovery incomplete. Inspect the retained resources and evidence.'
        Write-Host "Recovery cleanup complete. Evidence: $evidence"
        exit 0
    }

    $run = New-OpsRun $invocationKey
    $label = "org.opsforge.phase2b.run=$($run.Key)"
    Write-OpsEvidence 'run.json' $run

    $stage = 'image-inspection'
    $expectedRelease = [pscustomobject]@{
        version = $ExpectedApiVersion
        commitSha = $(if ($PSBoundParameters.ContainsKey('ExpectedCommitSha')) { $ExpectedCommitSha })
        buildTimestampUtc = $(if ($PSBoundParameters.ContainsKey('ExpectedBuildTimestampUtc')) { $ExpectedBuildTimestampUtc })
    }
    Write-OpsEvidence 'expected-artifacts.json' ([pscustomobject]@{
        frontend = [pscustomobject]@{ reference = $FrontendImage; id = $ExpectedFrontendImageId }
        api = [pscustomobject]@{ reference = $ApiImage; id = $ExpectedApiImageId; release = $expectedRelease }
    })
    $apiImageInfo = Invoke-OpsDocker image inspect --format '{{json .}}' $ApiImage | ConvertFrom-Json
    $webImageInfo = Invoke-OpsDocker image inspect --format '{{json .}}' $FrontendImage | ConvertFrom-Json
    Assert-Ops ($apiImageInfo.Id -ceq $ExpectedApiImageId) "API image ID mismatch: expected $ExpectedApiImageId, observed $($apiImageInfo.Id)."
    Assert-Ops ($webImageInfo.Id -ceq $ExpectedFrontendImageId) "Frontend image ID mismatch: expected $ExpectedFrontendImageId, observed $($webImageInfo.Id)."
    Assert-Ops ($apiImageInfo.Os -ceq 'linux' -and
        $apiImageInfo.Architecture -ceq 'amd64' -and $apiImageInfo.Config.User -ceq '1654' -and
        ($apiImageInfo.Config.Entrypoint -join '|') -ceq 'dotnet|OpsForge.Api.dll' -and
        @(Get-OpsKeys $apiImageInfo.Config.ExposedPorts) -ccontains '8080/tcp') 'Unexpected API image configuration.'
    Assert-Ops ($webImageInfo.Os -ceq 'linux' -and
        $webImageInfo.Architecture -ceq 'amd64' -and $webImageInfo.Config.User -ceq '101' -and
        $webImageInfo.Config.StopSignal -ceq 'SIGQUIT' -and
        ($webImageInfo.Config.Entrypoint -join '|') -ceq '/docker-entrypoint.sh' -and
        ($webImageInfo.Config.Cmd -join '|') -ceq 'nginx|-g|daemon off;' -and
        @(Get-OpsKeys $webImageInfo.Config.ExposedPorts) -ccontains '8080/tcp') 'Unexpected frontend image configuration.'
    $run.ApiImageId = $apiImageInfo.Id
    $run.WebImageId = $webImageInfo.Id
    Write-OpsEvidence 'run.json' $run
    Write-OpsEvidence 'images.json' @(
        foreach ($imageInfo in @($apiImageInfo, $webImageInfo)) {
            [pscustomobject]@{
                id = $imageInfo.Id; tags = $imageInfo.RepoTags; os = $imageInfo.Os; arch = $imageInfo.Architecture
                size = $imageInfo.Size; user = $imageInfo.Config.User; stopSignal = $imageInfo.Config.StopSignal
                entrypoint = $imageInfo.Config.Entrypoint; command = $imageInfo.Config.Cmd; ports = $imageInfo.Config.ExposedPorts
            }
        }
    )

    $stage = 'network-preflight'
    foreach ($id in @(Invoke-OpsDocker network ls --quiet)) {
        Invoke-OpsDocker network inspect --format '{{.Name}} {{json .IPAM.Config}}' $id
    }
    Get-NetRoute -AddressFamily IPv4 | Where-Object DestinationPrefix -ne '0.0.0.0/0' |
        Sort-Object DestinationPrefix | Select-Object DestinationPrefix, InterfaceAlias, NextHop |
        Format-Table -AutoSize | Out-Host
    Confirm-OpsRun
    $addresses = @($run.Gateway, $run.WebIp, $run.ApiAIp, $run.ApiBIp)
    Assert-Ops (@($addresses | Sort-Object -Unique).Count -eq 4) 'The gateway and container addresses must be distinct.'
    foreach ($address in $addresses) {
        $parsed = $null
        Assert-Ops ($address -match '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' -and [Net.IPAddress]::TryParse($address, [ref]$parsed)) 'Use IPv4 addresses for the bridge.'
    }
    Assert-Ops ($run.Subnet -match '^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$') 'Use an IPv4 CIDR for the bridge.'
    $existingNames = @(Invoke-OpsDocker container ls -a --format '{{.Names}}')
    foreach ($name in @($run.Web, $run.ApiA, $run.ApiB)) {
        Assert-Ops ($name -cnotin $existingNames) "Container name already exists: $name."
    }
    Assert-Ops ($run.Network -cnotin @(Invoke-OpsDocker network ls --format '{{.Name}}')) 'Network name already exists.'
    Assert-Ops (!(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $run.HostPort)) 'Host port is occupied.'
    Assert-Ops ((Read-Host "After checking the printed subnets and routes for $($run.Subnet), type CREATE") -ceq 'CREATE') 'Network creation was not confirmed.'

    $verification = 'in-progress'
    $resourceCreationAttempted = $false
    $url = "http://127.0.0.1:$($run.HostPort)"
    $requestBudget = [TimeSpan]::FromSeconds(24)
    $pollBudget = [TimeSpan]::FromSeconds(60)
    $httpRecords = [Collections.Generic.List[object]]::new()
    $browser = [ordered]@{}
    try {
        $stage = 'http-client-initialization'
        $client = New-OpsHttpClient

        $stage = 'network-create'
        Write-OpsEvidence 'cleanup.json' ([pscustomobject]@{ status = 'pending'; verification = $verification; passed = $false })
        $resourceCreationAttempted = $true
        $run.NetworkId = Invoke-OpsDocker network create --driver bridge --label $label `
            --subnet $run.Subnet --gateway $run.Gateway $run.Network
        Write-OpsEvidence 'run.json' $run
        $network = Get-OpsOwnedNetwork
        Assert-Ops ($null -ne $network -and $network.Id -ceq $run.NetworkId) 'Could not verify the new network.'
        Write-OpsEvidence 'network.json' ([pscustomobject]@{ name = $network.Name; id = $network.Id; driver = $network.Driver; ipam = $network.IPAM.Config })
        Confirm-OpsNetworkMembers @()

        $stage = 'frontend-start'
        $web = Start-OpsContainer 'Web' @('--ip', $run.WebIp, '--publish', "127.0.0.1:$($run.HostPort):8080/tcp")
        Confirm-OpsNetworkMembers @($web.Id)
        $stage = 'frontend-startup-http'
        $page = Wait-OpsHttp 'frontend-startup' '/' -RetryRefusal
        $initial = Get-OpsFrontendIdentity
        Assert-Ops ($initial.id -ceq $web.Id -and $initial.restartCount -eq 0 -and
            $initial.startedAt -ceq $web.State.StartedAt) 'Frontend changed since Docker run.'
        Write-OpsEvidence 'frontend-initial.json' $initial
        $stage = 'frontend-static-and-cache'
        Confirm-OpsStatic $page
        $stage = 'gateway-before-api'
        Confirm-OpsGateway 'no-api-yet' '/health/live' (Read-OpsHttp '/health/live')
        $stage = 'frontend-runtime'
        Confirm-OpsRuntime $web

        $stage = 'api-a-start'
        $apiA = Start-OpsApi 'ApiA' $run.ApiAIp
        Confirm-OpsNetworkMembers @($web.Id, $apiA.Id)
        $stage = 'api-a-proxy'
        Confirm-OpsApiHttp 'api-a' $expectedRelease
        Save-OpsFrontendIdentity 'api-a' $initial
        $stage = 'api-and-health-route-boundaries'
        foreach ($path in @('/api', '/api/', '/health', '/health/')) {
            $reply = Read-OpsHttp $path
            Save-OpsHttp 'gateway-route-miss' $path $reply
            Assert-Ops ($reply.code -eq 404 -and !$reply.body.Contains('<div id="root"></div>') -and
                (Test-OpsCache $reply.cache 'no-store')) "Expected a proxied route miss on $path."
        }
        $stage = 'browser-api-a'
        Confirm-OpsBrowser 'api-a' 'Open the dashboard. Verify same-origin traffic, healthy liveness, unhealthy readiness, the expected API version and release metadata, and an incident-list error.'

        $stage = 'api-a-removal'
        Assert-Ops ((Remove-OpsOwnedContainer 'ApiA') -ceq 'removed-after-clean-exit') 'API A was not removed gracefully.'
        Confirm-OpsNetworkMembers @($web.Id)
        $stage = 'gateway-without-api'
        Confirm-OpsGateway 'api-absent' '/health/live' (Read-OpsHttp '/health/live')
        Confirm-OpsHtml 'api-absent' '/' (Read-OpsHttp '/')
        Save-OpsFrontendIdentity 'api-absent' $initial
        $stage = 'browser-api-absent'
        Confirm-OpsBrowser 'api-absent' 'Refresh status in the same tab. Verify Unknown results and historical values.'
        Confirm-OpsNetworkMembers @($web.Id)

        $stage = 'api-b-start'
        $apiB = Start-OpsApi 'ApiB' $run.ApiBIp
        $addressA = $apiA.NetworkSettings.Networks.PSObject.Properties[$run.Network].Value.IPAddress
        $addressB = $apiB.NetworkSettings.Networks.PSObject.Properties[$run.Network].Value.IPAddress
        Assert-Ops ($apiA.Id -cne $apiB.Id -and $addressA -cne $addressB) 'Replacement did not change both container ID and IP.'
        Confirm-OpsNetworkMembers @($web.Id, $apiB.Id)
        $stage = 'api-b-proxy-recovery'
        Confirm-OpsApiHttp 'api-b' $expectedRelease
        Save-OpsFrontendIdentity 'api-b' $initial
        $stage = 'browser-api-b'
        Confirm-OpsBrowser 'api-b' 'Refresh status. Verify liveness and version recover, readiness stays Unhealthy and the dashboard remains available.'
        Save-OpsFrontendIdentity 'after-browser' $initial
        $verification = 'passed'
    } catch {
        $verificationFailure = $_
        $verificationStage = $stage
        $verification = 'failed'
    } finally {
        if ($null -ne $client) {
            try { $client.Dispose() }
            catch {
                $disposeFailure = $_
                $verification = 'failed'
            }
        }
        if ($resourceCreationAttempted) {
            try { $cleanup = Complete-OpsExperiment $verification }
            catch { $cleanupFailure = $_ }
        }
    }

    if ($cleanup) {
        foreach ($problem in $cleanup.errors) { Write-Warning $problem }
    }
    if ($verificationFailure) { $stage = $verificationStage; throw $verificationFailure }
    if ($disposeFailure) { $stage = 'http-client-disposal'; throw $disposeFailure }
    $stage = 'cleanup'
    if ($cleanupFailure) { throw $cleanupFailure }
    Assert-Ops ($cleanup -and $cleanup.passed) 'Verification or cleanup incomplete.'
    Write-Host "Phase 2B smoke checks passed. Evidence: $evidence"
    exit 0
} catch {
    $failure = Get-OpsFailureEvidence $stage $_
    if ($disposeFailure -and $stage -cne 'http-client-disposal') {
        $failure | Add-Member -NotePropertyName disposalFailure -NotePropertyValue (Get-OpsFailureEvidence 'http-client-disposal' $disposeFailure)
    }
    if ($cleanupFailure -and $stage -cne 'cleanup') {
        $failure | Add-Member -NotePropertyName cleanupFailure -NotePropertyValue (Get-OpsFailureEvidence 'cleanup' $cleanupFailure)
    }
    if ($evidence) {
        try { Write-OpsEvidence 'failure.json' $failure }
        catch { [Console]::Error.WriteLine("Could not save failure evidence: $($_.Exception.Message)") }
    }
    [Console]::Error.WriteLine("Phase 2B failed at stage '$stage'. Evidence: $evidence")
    [Console]::Error.WriteLine($failure.exception)
    exit 1
}
