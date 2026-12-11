#requires -Version 7.5
$ErrorActionPreference = 'Stop'
$directory = Join-Path ([IO.Path]::GetTempPath()) "opsforge-security-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $directory
$manifestPath = Join-Path $directory 'release-manifest.json'
$source = 'Example/OpsForge'
$commit = 'a' * 40
$old = '868fccd27f752000addd8dc0aa1c808b82376059'
$manifest = @{
    schemaVersion = 1; applicationVersion = '0.1.0'; buildTimestampUtc = '2026-01-02T03:04:05Z'
    commitSha = $commit; runId = '20'; runAttempt = '2'; platform = 'linux/amd64'
    images = @{}
}
foreach ($role in 'api', 'web', 'migrate') {
    $name = "ghcr.io/example/opsforge-$role"
    $manifest.images[$role] = @{ repository = $name; tag = "sha-$commit-20-2"; reference = "$name@sha256:$('b' * 64)" }
}

function gh {
    $target = $args[2] -creplace '^oci://', ''
    $name, $digest = $target.Split('@')
    $sha = if ($case -eq 'legacy strict') { $old } else { $commit }
    if ('Example/OpsForge/.github/workflows/ci.yml' -cnotin $args -or 'refs/heads/main' -cnotin $args -or
        $args[$args.IndexOf('--source-digest') + 1] -cne $sha -or
        $args[$args.IndexOf('--signer-digest') + 1] -cne $sha -or
        '--deny-self-hosted-runners' -cnotin $args) { throw 'Identity constraints missing.' }
    $predicate = $args[-1]
    $trace.Add($predicate)
    if ($case -in 'wrong signer', 'legacy strict' -or ($case -eq 'missing SBOM' -and $predicate -like '*cyclonedx*')) {
        $global:LASTEXITCODE = 1
        return
    }
    $global:LASTEXITCODE = 0
    ConvertTo-Json -AsArray -Depth 10 @{
        verificationResult = @{ statement = @{
            predicateType = $predicate
            subject = @(@{
                name = if ($case -eq 'wrong subject') { 'ghcr.io/example/other' } else { $name }
                digest = @{ sha256 = if ($case -eq 'wrong digest') { 'c' * 64 } else { $digest.Split(':')[1] } }
            })
            predicate = @{
                runDetails = @{ metadata = @{ invocationId = if ($case -eq 'wrong attempt') {
                    "https://github.com/$source/actions/runs/20/attempts/1"
                } else { "https://github.com/$source/actions/runs/20/attempts/2" } } }
                buildDefinition = @{ internalParameters = @{ github = @{
                    event_name = if ($case -eq 'wrong event') { 'workflow_dispatch' } else { 'push' }
                } } }
            }
        } }
    }
}

function Assert-Failure([scriptblock]$Action, [string]$Expected) {
    try { & $Action; throw 'Expected failure did not occur.' }
    catch { if ($_.Exception.Message -notlike $Expected) { throw } }
}

function New-Run([int]$Id, [string]$Created, [string]$Event = 'push') {
    $repo = @{ id = 42; full_name = $source; fork = $false }
    @{ id = $Id; run_attempt = 2; path = '.github/workflows/ci.yml'; status = 'completed'; conclusion = 'success'
       event = $Event; head_branch = 'main'; created_at = $Created; head_sha = $commit; repository = $repo; head_repository = $repo }
}

function Invoke-RestMethod($Uri) {
    $path = $Uri -creplace '^https://api.github.com/repos/Example/OpsForge/actions/', ''
    switch -Regex ($path) {
        '^workflows/ci.yml/runs\?' {
            $runs = if ($case -ne 'no staged release') { @(
                (New-Run 19 '2026-01-01T04:00:00Z'),
                (New-Run 21 '2026-01-03T04:00:00Z'),
                (New-Run 20 '2026-01-02T04:00:00Z'),
                (New-Run 22 '2026-01-04T04:00:00Z' 'pull_request')
            ) } else { @((New-Run 21 '2026-01-03T04:00:00Z')) }
            @{ workflow_runs = $runs }
            break
        }
        '^runs/(20|21)/attempts/2/jobs\?' {
            $jobs = @(
                @{ name = 'Verify published release in temporary staging'; status = 'completed'
                   conclusion = if ($Matches[1] -eq '21') { 'skipped' } else { 'success' } }
                @{ name = 'Publish release images'; status = 'completed'; conclusion = 'success'
                   started_at = '2026-01-02T03:00:00Z'; completed_at = '2026-01-02T05:00:00Z'
                   steps = @(@{ name = 'Upload release manifest'; status = 'completed'; conclusion = 'success' }) }
            )
            @{ total_count = $jobs.Count; jobs = $jobs }
            break
        }
        '^runs/20/attempts/2$' { New-Run 20 '2026-01-02T04:00:00Z'; break }
        '^runs/20/artifacts\?.*name=opsforge-release-20-2$' {
            @{ artifacts = @(@{ id = 75; name = 'opsforge-release-20-2'; expired = ($case -eq 'expired evidence') }) }
            break
        }
        '^artifacts/75$' {
            @{
                id = 75; name = 'opsforge-release-20-2'; expired = $false; digest = "sha256:$('b' * 64)"
                created_at = '2026-01-02T04:30:00Z'
                workflow_run = @{ id = 20; repository_id = 42; head_repository_id = 42; head_sha = $commit; head_branch = 'main' }
            }
            break
        }
        default { throw 'Unexpected metadata fixture request.' }
    }
}

$originalToken = $env:GH_TOKEN
$env:GH_TOKEN = 'fixture-token'
try {
    $verify = Join-Path $PSScriptRoot 'Verify-ReleaseProvenance.ps1'
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $manifestPath
    $options = @{ Repository = $source; Manifest = $manifestPath }
    foreach ($case in 'valid', 'wrong signer', 'missing SBOM', 'wrong digest', 'wrong subject', 'wrong attempt', 'wrong event') {
        $trace = [Collections.Generic.List[string]]::new()
        if ($case -eq 'valid') {
            & $verify @options
            if ($trace.Count -ne 6) { throw 'Every image requires two attestations.' }
        } else {
            Assert-Failure { & $verify @options } '*attestation*for*'
        }
        "PASS attestation / $case"
    }
    $case = 'legacy strict'
    $trace = [Collections.Generic.List[string]]::new()
    $manifest.commitSha = $old
    foreach ($role in 'api', 'web', 'migrate') { $manifest.images[$role].tag = "sha-$old-20-2" }
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $manifestPath
    & $verify @options -AllowLegacy
    if ($trace.Count) { throw 'Historical release must use only the explicit compatibility policy.' }
    Assert-Failure { & $verify @options } '*attestation*for*'
    'PASS historical release / explicit legacy mode only'

    $select = Join-Path $PSScriptRoot 'Select-PublishedRelease.ps1'
    $options = @{ Repository = $source; RepositoryId = 42 }
    $case = 'scheduled'
    $recent = & $select @options
    if ($recent.RunId -cne '20' -or $recent.Attempt -cne '2' -or $recent.ArtifactId -cne '75') { throw 'Wrong selected release.' }
    'PASS scheduled / newest staged trusted run'
    $manual = & $select @options -RunId 20 -Attempt 2 -ArtifactId 75
    if ($manual.CommitSha -cne $commit) { throw 'Wrong explicitly selected release.' }
    'PASS manual / explicit trusted run attempt and artifact'
    $case = 'expired evidence'
    Assert-Failure { & $select @options } '*manifest is missing, expired or ambiguous*'
    'PASS scheduled / expired evidence fails without fallback'
    $case = 'no staged release'
    Assert-Failure { & $select @options } '*No verified main release*'
    'PASS scheduled / no staged release'
} finally {
    $env:GH_TOKEN = $originalToken
    Remove-Item -LiteralPath $manifestPath
    Remove-Item -LiteralPath $directory
}

# The suite succeeded even though an expected gh failure left a nonzero native status.
exit 0
