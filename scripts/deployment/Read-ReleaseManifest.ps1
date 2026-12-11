[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9-]+/OpsForge\z')][string]$Repository,
    [string]$ExpectedCommitSha,
    [string]$ExpectedRunId,
    [string]$ExpectedRunAttempt
)

$ErrorActionPreference = 'Stop'

function Assert-Fields($Object, [string[]]$Names, [string]$Location) {
    if ($Object.ValueKind -ne [Text.Json.JsonValueKind]::Object) {
        throw "Expected an object at $Location."
    }
    $actual = @($Object.EnumerateObject() | ForEach-Object Name)
    if ($actual.Count -ne $Names.Count) {
        throw "Unexpected or duplicate fields at $Location."
    }
    foreach ($name in $Names) {
        if ($name -cnotin $actual) { throw "Missing or duplicate field $Location.$name." }
    }
}

function Read-MatchingString($Object, [string]$Name, [string]$Pattern) {
    $property = $Object.GetProperty($Name)
    if ($property.ValueKind -ne [Text.Json.JsonValueKind]::String -or $property.GetString() -cnotmatch $Pattern) {
        throw "Invalid manifest field: $Name."
    }
    $property.GetString()
}

$file = Get-Item -LiteralPath $Path
if ($file -isnot [IO.FileInfo] -or $file.Length -gt 16384) { throw 'Expected a small release manifest file.' }
try {
    $document = [Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($file.FullName))
} catch [Text.Json.JsonException] {
    throw 'Release manifest is not valid JSON.'
}
try {
    $root = $document.RootElement
    Assert-Fields $root @('schemaVersion', 'applicationVersion', 'commitSha', 'buildTimestampUtc', 'runId', 'runAttempt', 'platform', 'images') 'release'
    if ($root.GetProperty('schemaVersion').GetRawText() -cne '1') { throw 'Unsupported release manifest schema.' }
    $version = Read-MatchingString $root 'applicationVersion' '\A[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)*\z'
    $commit = Read-MatchingString $root 'commitSha' '\A[0-9a-f]{40}\z'
    $created = Read-MatchingString $root 'buildTimestampUtc' '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z'
    $utc = [datetime]::MinValue
    if (![datetime]::TryParseExact($created, "yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None, [ref]$utc)) {
        throw 'Invalid build timestamp.'
    }
    $run = Read-MatchingString $root 'runId' '\A[1-9][0-9]*\z'
    $attempt = Read-MatchingString $root 'runAttempt' '\A[1-9][0-9]*\z'
    $platform = Read-MatchingString $root 'platform' '\Alinux/amd64\z'
    if (($ExpectedCommitSha -and $commit -cne $ExpectedCommitSha) -or
        ($ExpectedRunId -and $run -cne $ExpectedRunId) -or
        ($ExpectedRunAttempt -and $attempt -cne $ExpectedRunAttempt)) {
        throw 'Release manifest does not match the expected commit, workflow run or attempt.'
    }

    $owner = $Repository.Split('/')[0].ToLowerInvariant()
    $imageObject = $root.GetProperty('images')
    $roles = @('api', 'web', 'migrate')
    Assert-Fields $imageObject $roles 'images'
    $images = @{}
    foreach ($role in $roles) {
        $image = $imageObject.GetProperty($role)
        Assert-Fields $image @('repository', 'tag', 'reference') "images.$role"
        $expectedRepository = [regex]::Escape("ghcr.io/$owner/opsforge-$role")
        $null = Read-MatchingString $image 'repository' "\A$expectedRepository\z"
        $null = Read-MatchingString $image 'tag' "\Asha-$commit-$run-$attempt\z"
        $images[$role] = Read-MatchingString $image 'reference' "\A$expectedRepository@sha256:[0-9a-f]{64}\z"
    }
    [pscustomobject]@{
        ApplicationVersion = $version
        CommitSha = $commit
        BuildTimestampUtc = $created
        RunId = $run
        RunAttempt = $attempt
        Platform = $platform
        Images = $images
    }
} finally {
    $document.Dispose()
}
