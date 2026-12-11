#requires -Version 7.5
$ErrorActionPreference = 'Stop'
$directory = Join-Path $PSScriptRoot '../deployment'
. (Join-Path $directory 'Rollback.Transaction.ps1')

function Assert-Equal($Actual, $Expected, $Check) {
    if ($Actual -cne $Expected) { throw "$Check expected '$Expected', observed '$Actual'." }
}

$projectName = 'opsforge-drill-offline'
$baseline = [pscustomobject]@{ CommitSha = 'a' * 40; RunId = '11'; RunAttempt = '1'; Role = 'baseline' }
$candidate = [pscustomobject]@{ CommitSha = 'b' * 40; RunId = '12'; RunAttempt = '1'; Role = 'candidate' }

function Get-DrillReleaseImages($Release) {
    if ($case -eq 'baseline image mismatch' -and $Release.Role -eq 'baseline') {
        throw [IO.InvalidDataException]::new('Invalid OCI release identity.')
    }
    @{ migrate = $Release.Role }
}
function Enter-DrillProjectLock {
    if ($case -eq 'concurrent transaction') { throw 'Lock already held.' }
    'lock-id'
}
function Exit-DrillProjectLock($Id) {
    Assert-Equal $Id 'lock-id' 'Lock ownership'
    $trace.Add('unlock')
}
function Assert-DrillProjectIsEmpty {
    if ($case -eq 'occupied project') { throw 'Project already exists.' }
}
function Get-DrillMigrationSignature($Release) {
    if ($Release.Role -eq 'candidate') {
        if ($case -eq 'unverified artifacts') { throw 'Cannot copy migration artifact.' }
        if ($case -eq 'different artifacts') { return "$('c' * 64):$('d' * 64)" }
    }
    "$('a' * 64):$('b' * 64)"
}
function Start-DrillBaseline { $trace.Add('baseline-start') }
function Assert-ReleaseHttp($Release) {
    if ($Release.Role -eq 'candidate' -and $case -in 'real candidate failure', 'database unavailable', 'volume changed', 'unconfirmed migration') {
        throw 'Candidate readiness failed.'
    }
}
function New-DrillIncident { @{ id = 42; createdAtUtc = 'unchanged' } }
function Stop-DrillApplication { $trace.Add('fence') }
function Invoke-DrillMigration($Release) {
    $trace.Add("migrate-$($Release.Role)")
    if ($Release.Role -eq 'candidate' -and $case -eq 'migration failed') { throw 'Migration failed.' }
    if ($Release.Role -eq 'candidate' -and $case -eq 'migration timeout') { throw [TimeoutException]::new('Migration result unknown.') }
    "migration-$($Release.Role)"
}
function Start-DrillApplication($Release) {
    $trace.Add("start-$($Release.Role)")
    if ($Release.Role -eq 'baseline' -and $case -eq 'recovery failed') { throw 'Baseline did not start.' }
    if ($Release.Role -eq 'candidate' -and $case -eq 'container mismatch') {
        throw [IO.InvalidDataException]::new('Candidate image mismatch.')
    }
}
function Assert-DrillApplication {}
function Assert-DrillMigration {
    $trace.Add('check-candidate-migration')
    if ($case -eq 'unconfirmed migration') { throw [IO.InvalidDataException]::new('Completion cannot be verified.') }
}
function Get-DrillDatabase($Expected) {
    if ($Expected -and $trace.Contains('check-candidate-migration') -and $case -in 'database unavailable', 'volume changed') {
        throw [IO.InvalidDataException]::new('Database or volume identity cannot be verified.')
    }
    @{ Id = 'sql-id'; Volume = 'volume-id'; Name = 'opsforge-drill-offline_sql_data' }
}
function Assert-DrillData($Incident, $Database) {
    Assert-Equal $Incident.id 42 'Incident snapshot'
    Assert-Equal $Database.Volume 'volume-id' 'Volume snapshot'
    if ($case -eq 'data changed' -and $trace.Contains('start-candidate')) {
        throw [IO.InvalidDataException]::new('Incident changed.')
    }
}
function Get-DrillServiceState { 'web exited' }
function Remove-DrillStack($Database) {
    Assert-Equal $Database.Id 'sql-id' 'Cleanup database ownership'
    $trace.Add('cleanup')
    if ($case -eq 'cleanup failed') { throw 'Temporary resources remain.' }
}

# Each row describes the expected end state of the real coordinator with synthetic Docker and HTTP outcomes.
$cases = @(
    @('candidate success',        $false, $true,  'Accepted',     'NotEvaluated',                     'NotAttempted',                'ProjectAndVolumeRemoved'),
    @('injected failure',          $true,  $true,  'Rejected',     'Eligible',                         'BaselineRestoredAndVerified', 'ProjectAndVolumeRemoved'),
    @('real candidate failure',   $false, $false, 'Rejected',     'Eligible',                         'BaselineRestoredAndVerified', 'ProjectAndVolumeRemoved'),
    @('baseline image mismatch',  $false, $false, 'NotAttempted', 'NotEvaluated',                     'OperatorIntervention',        'NotNeeded'),
    @('different artifacts',      $false, $false, 'NotAttempted', 'IncompatibleOrUnverifiedArtifacts', 'OperatorIntervention',       'NotNeeded'),
    @('unverified artifacts',     $false, $false, 'NotAttempted', 'IncompatibleOrUnverifiedArtifacts', 'OperatorIntervention',       'NotNeeded'),
    @('migration failed',         $false, $false, 'Rejected',     'MigrationUnconfirmed',            'OperatorIntervention',        'PreservedForInspection'),
    @('migration timeout',        $false, $false, 'Rejected',     'MigrationUnconfirmed',            'OperatorIntervention',        'PreservedForInspection'),
    @('unconfirmed migration',    $false, $false, 'Rejected',     'MigrationUnconfirmed',            'OperatorIntervention',        'PreservedForInspection'),
    @('database unavailable',     $false, $false, 'Rejected',     'DatabaseUnhealthyOrChanged',      'OperatorIntervention',        'PreservedForInspection'),
    @('volume changed',           $false, $false, 'Rejected',     'DatabaseUnhealthyOrChanged',      'OperatorIntervention',        'PreservedForInspection'),
    @('recovery failed',           $true, $false, 'Rejected',     'Eligible',                         'Failed',                      'PreservedForInspection'),
    @('container mismatch',       $false, $false, 'Rejected',     'AmbiguousOrUntrustedState',       'OperatorIntervention',        'PreservedForInspection'),
    @('data changed',             $false, $false, 'Rejected',     'AmbiguousOrUntrustedState',       'OperatorIntervention',        'PreservedForInspection'),
    @('concurrent transaction',   $false, $false, 'NotAttempted', 'NotEvaluated',                     'OperatorIntervention',        'NotNeeded'),
    @('occupied project',         $false, $false, 'NotAttempted', 'NotEvaluated',                     'OperatorIntervention',        'NotNeeded'),
    @('cleanup failed',            $true, $false, 'Rejected',     'Eligible',                         'BaselineRestoredAndVerified', 'Failed')
)
foreach ($row in $cases) {
    $case, $inject, $pass, $status, $eligible, $recovery, $cleanup = $row
    $trace = [Collections.Generic.List[string]]::new()
    $result = Invoke-RollbackTransaction $baseline $candidate $inject
    Assert-Equal $result.verificationPassed $pass "$case / verification"
    Assert-Equal $result.candidateStatus $status "$case / candidate status"
    Assert-Equal $result.rollbackEligibility $eligible "$case / eligibility"
    Assert-Equal $result.recovery $recovery "$case / recovery"
    Assert-Equal $result.cleanup $cleanup "$case / cleanup"
    Assert-Equal @($trace | Where-Object { $_ -eq 'migrate-baseline' }).Count ([int]($eligible -eq 'Eligible')) "$case / rollback count"
    $expectedActive = switch ($recovery) {
        'BaselineRestoredAndVerified' { $result.baseline }
        'NotAttempted' { $result.candidate }
        default { $null }
    }
    Assert-Equal $result.verifiedActiveRelease $expectedActive "$case / active release"
    if ($expectedActive) {
        Assert-Equal $result.dataPreserved $true "$case / data"
        Assert-Equal $result.volumePreserved $true "$case / volume"
    }
    if ($status -in 'Accepted', 'Rejected') {
        Assert-Equal $trace[$trace.IndexOf('migrate-candidate') - 1] 'fence' "$case / writes stopped before migration"
    } else {
        Assert-Equal $trace.Contains('baseline-start') $false "$case / deployment was blocked"
    }
    Assert-Equal $trace.Contains('unlock') ($case -notin 'concurrent transaction', 'baseline image mismatch') "$case / lock release"
    "PASS $case"
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) "opsforge-rollback-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $tmp
try {
    $valid = Join-Path $tmp 'valid.json'
    $bad = Join-Path $tmp 'invalid.json'
    $manifest = @{
        schemaVersion = 1; applicationVersion = '0.1.0'; commitSha = 'a' * 40
        buildTimestampUtc = '2026-01-02T03:04:05Z'; runId = '11'; runAttempt = '1'; platform = 'linux/amd64'
        images = @{}
    }
    foreach ($role in 'api', 'web', 'migrate') {
        $image = "ghcr.io/example/opsforge-$role"
        $manifest.images[$role] = @{ repository = $image; tag = "sha-$('a' * 40)-11-1"; reference = "$image@sha256:$('b' * 64)" }
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $valid
    '{}' | Set-Content -LiteralPath $bad
    foreach ($check in @(@($bad, 'Unexpected or duplicate fields'), @($valid, 'Select two distinct published releases'))) {
        $message = $null
        try {
            # Both checks must reject before any Docker command can execute.
            & (Join-Path $directory 'Invoke-OpsForgeRollbackDrill.ps1') -BaselineManifest $check[0] -CandidateManifest $valid -Repository 'Example/OpsForge'
        } catch { $message = $_.Exception.Message }
        if ($message -notlike "$($check[1])*") { throw "Unexpected manifest rejection: $message" }
        "PASS $($check[1])"
    }
} finally {
    Remove-Item -LiteralPath $valid, $bad
    Remove-Item -LiteralPath $tmp
}
"Passed $($cases.Count + 2) offline rollback checks."

function Invoke-RestMethod($Uri) {
    # Fixtures reproduce the shape of the GitHub REST responses without making network calls.
    switch -Wildcard ($Uri) {
        '*/runs/11/attempts/2' {
            @{
                id = 11; run_attempt = 2; path = '.github/workflows/ci.yml'; status = 'completed'; conclusion = 'success'
                repository = @{ id = 21; full_name = 'Example/OpsForge'; fork = $false }
                head_repository = @{ id = 21; full_name = 'Example/OpsForge'; fork = ($case -eq 'fork') }
                head_branch = 'main'; head_sha = 'a' * 40
                event = if ($case -eq 'PR') { 'pull_request' } else { 'push' }
            }
        }
        '*/runs/11/attempts/2/jobs?per_page=100' {
            @{
                total_count = 2
                jobs = @(
                    @{
                        name = 'Publish release images'; status = 'completed'; conclusion = 'success'
                        started_at = '2026-01-02T03:00:00Z'; completed_at = '2026-01-02T03:05:00Z'
                        steps = @(@{
                            name = 'Upload release manifest'; status = 'completed'
                            conclusion = if ($case -eq 'unsuccessful upload') { 'failure' } else { 'success' }
                        })
                    }
                    @{
                        name = 'Verify published release in temporary staging'; status = 'completed'
                        conclusion = if ($case -eq 'missing staging acceptance') { 'skipped' } else { 'success' }
                    }
                )
            }
        }
        '*/artifacts/31' {
            @{
                id = 31; expired = $false
                name = if ($case -eq 'wrong attempt artifact') { 'opsforge-release-11-1' } else { 'opsforge-release-11-2' }
                digest = if ($case -eq 'invalid artifact digest') { 'sha256:abc' } else { "sha256:$('b' * 64)" }
                created_at = if ($case -eq 'artifact outside job window') { '2026-01-02T03:05:01Z' } else { '2026-01-02T03:04:59Z' }
                workflow_run = @{ id = 11; repository_id = 21; head_repository_id = 21; head_branch = 'main'; head_sha = 'a' * 40 }
            }
        }
        default { throw 'Unexpected GitHub metadata request.' }
    }
}

$originalToken = $env:GH_TOKEN
$env:GH_TOKEN = 'fixture-token'
try {
    $provenance = Join-Path $directory 'Confirm-PublishedRelease.ps1'
    $inputs = @{ Repository = 'Example/OpsForge'; RepositoryId = 21; RunId = '11'; Attempt = '2'; ArtifactId = '31' }
    $fixtureCases = [ordered]@{
        'valid' = $null
        'PR' = 'Select a successful main push run*'
        'fork' = 'Select a successful main push run*'
        'missing staging acceptance' = 'The Last Known Good release must have passed*'
        'unsuccessful upload' = 'The selected publication job did not upload*'
        'wrong attempt artifact' = 'The selected artifact is unverified*'
        'invalid artifact digest' = 'The selected artifact is unverified*'
        'artifact outside job window' = 'The selected artifact is unverified*'
    }
    foreach ($case in $fixtureCases.Keys) {
        $sha = $null
        $message = $null
        try { $sha = & $provenance @inputs -RequireStagingVerification } catch { $message = $_.Exception.Message }
        if ($fixtureCases[$case]) {
            if ($message -notlike $fixtureCases[$case] -or $sha) { throw "Unexpected provenance result for $case. $message" }
        } else {
            Assert-Equal $sha ('a' * 40) "$case / provenance commit"
        }
        "PASS provenance / $case"
    }
    "Passed $($fixtureCases.Count) offline release provenance checks."
} finally {
    $env:GH_TOKEN = $originalToken
}
