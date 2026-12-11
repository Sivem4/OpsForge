#requires -Version 7.5
$ErrorActionPreference = 'Stop'
$validate = Join-Path $PSScriptRoot '../deployment/Read-ReleaseManifest.ps1'
$file = [IO.Path]::GetTempFileName()
$repository = 'Example/opsforge'
$commit = 'a' * 40
$digest = 'b' * 64
$fixture = [ordered]@{
    schemaVersion = 1
    applicationVersion = '0.1.0'
    commitSha = $commit
    buildTimestampUtc = '2026-01-02T03:04:05Z'
    runId = '12345'
    runAttempt = '2'
    platform = 'linux/amd64'
    images = [ordered]@{}
}
foreach ($role in 'api', 'web', 'migrate') {
    $name = "ghcr.io/example/opsforge-$role"
    $fixture.images[$role] = @{ repository = $name; tag = "sha-$commit-12345-2"; reference = "$name@sha256:$digest" }
}
$valid = $fixture | ConvertTo-Json -Depth 5 -Compress
$identity = @{ ExpectedCommitSha = $commit; ExpectedRunId = '12345'; ExpectedRunAttempt = '2' }

try {
    [IO.File]::WriteAllText($file, $valid)
    $release = & $validate -Path $file -Repository $repository @identity
    if ($release.CommitSha -cne $commit -or $release.Images.api -cne "ghcr.io/example/opsforge-api@sha256:$digest") {
        throw 'Valid manifest did not preserve the release identity.'
    }

    $cases = [ordered]@{
        'invalid JSON' = '{'
        'duplicate field' = $valid.Replace('"schemaVersion":1', '"schemaVersion":1,"schemaVersion":1')
        'wrong schema' = $valid.Replace('"schemaVersion":1', '"schemaVersion":2')
        'wrong platform' = $valid.Replace('linux/amd64', 'linux/arm64')
        'invalid date' = $valid.Replace('2026-01-02', '2026-02-31')
        'wrong registry' = $valid.Replace('ghcr.io', 'docker.io')
        'wrong owner' = $valid.Replace('ghcr.io/example/', 'ghcr.io/thirdparty/')
        'wrong image repository' = $valid.Replace('opsforge-api', 'unrelated-api')
        'mutable tag reference' = $valid.Replace("@sha256:$digest", ':latest')
        'short digest' = $valid.Replace($digest, 'abc')
        'wrong tag attempt' = $valid.Replace("-12345-2", '-12345-3')
        'invalid version' = $valid.Replace('"0.1.0"', '"preview"')
        'numeric run ID' = $valid.Replace('"12345"', '12345')
        'wrong commit' = $valid.Replace($commit, ('c' * 40))
        'wrong run ID' = $valid.Replace('12345', '54321')
        'wrong run attempt' = $valid.Replace('"runAttempt":"2"', '"runAttempt":"1"').Replace('-12345-2', '-12345-1')
    }
    $missing = $valid | ConvertFrom-Json -DateKind String -AsHashtable
    $missing.images.Remove('migrate')
    $cases['missing role'] = $missing | ConvertTo-Json -Depth 5 -Compress
    foreach ($case in $cases.GetEnumerator()) {
        [IO.File]::WriteAllText($file, $case.Value)
        $accepted = $true
        try {
            $null = & $validate -Path $file -Repository $repository @identity
        } catch {
            $accepted = $false
        }
        if ($accepted) { throw "Invalid manifest accepted: $($case.Name)." }
        Write-Host "Rejected $($case.Name)."
    }
    "Valid manifest accepted and $($cases.Count) negative cases rejected."
} finally {
    Remove-Item -LiteralPath $file
}
