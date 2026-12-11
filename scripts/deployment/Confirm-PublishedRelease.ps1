#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9-]+/OpsForge\z')][string]$Repository,
    [Parameter(Mandatory)][long]$RepositoryId,
    [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]{0,18}\z')][string]$RunId,
    [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]{0,8}\z')][string]$Attempt,
    [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]{0,18}\z')][string]$ArtifactId,
    [switch]$RequireStagingVerification
)

$ErrorActionPreference = 'Stop'
if (!$env:GH_TOKEN) { throw 'A read-only GitHub token is required.' }
$headers = @{
    Authorization = "Bearer $env:GH_TOKEN"
    Accept = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
}

function Read-GitHubMetadata([string]$Path) {
    try {
        Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/actions/$Path" -Headers $headers -MaximumRedirection 0 -ConnectionTimeoutSeconds 10 -OperationTimeoutSeconds 20
    } catch {
        throw 'GitHub could not verify the selected release metadata.'
    }
}

$attemptPath = "runs/$RunId/attempts/$Attempt"
$run = Read-GitHubMetadata $attemptPath
if ([string]$run.id -cne $RunId -or [string]$run.run_attempt -cne $Attempt -or
    $run.path -cnotin '.github/workflows/ci.yml', '.github/workflows/ci.yml@refs/heads/main' -or
    $run.event -cne 'push' -or $run.head_branch -cne 'main' -or
    $run.status -cne 'completed' -or $run.conclusion -cne 'success' -or
    $run.repository.id -ne $RepositoryId -or $run.head_repository.id -ne $RepositoryId -or
    $run.repository.full_name -ne $Repository -or $run.head_repository.full_name -ne $Repository -or
    $run.repository.fork -ne $false -or $run.head_repository.fork -ne $false -or
    $run.head_sha -cnotmatch '\A[0-9a-f]{40}\z') {
    throw 'Select a successful main push run of the trusted CI workflow in this repository.'
}

$jobResult = Read-GitHubMetadata "$attemptPath/jobs?per_page=100"
if ($jobResult.total_count -ne @($jobResult.jobs).Count) { throw 'The selected attempt has incomplete job evidence.' }
if ($RequireStagingVerification) {
    $staging = @($jobResult.jobs | Where-Object name -CEQ 'Verify published release in temporary staging')
    if ($staging.Count -ne 1 -or $staging[0].status -cne 'completed' -or $staging[0].conclusion -cne 'success') {
        throw 'The Last Known Good release must have passed temporary staging verification.'
    }
}
$jobs = @($jobResult.jobs | Where-Object name -CEQ 'Publish release images')
if ($jobs.Count -ne 1 -or $jobs[0].status -cne 'completed' -or $jobs[0].conclusion -cne 'success') {
    throw 'The selected attempt has no unique successful publication job.'
}
$uploads = @($jobs[0].steps | Where-Object name -CEQ 'Upload release manifest')
if ($uploads.Count -ne 1 -or $uploads[0].conclusion -cne 'success' -or $uploads[0].status -cne 'completed') {
    throw 'The selected publication job did not upload a release manifest.'
}

$artifact = Read-GitHubMetadata "artifacts/$ArtifactId"
if ([string]$artifact.id -cne $ArtifactId -or $artifact.expired -ne $false -or
    $artifact.name -cne "opsforge-release-$RunId-$Attempt" -or
    $artifact.digest -cnotmatch '\Asha256:[0-9a-f]{64}\z' -or
    [string]$artifact.workflow_run.id -cne $RunId -or $artifact.workflow_run.repository_id -ne $RepositoryId -or
    $artifact.workflow_run.head_repository_id -ne $RepositoryId -or $artifact.workflow_run.head_branch -cne 'main' -or
    $artifact.workflow_run.head_sha -cne $run.head_sha -or
    !$artifact.created_at -or !$jobs[0].started_at -or !$jobs[0].completed_at -or
    [datetimeoffset]$artifact.created_at -lt [datetimeoffset]$jobs[0].started_at -or
    [datetimeoffset]$artifact.created_at -gt [datetimeoffset]$jobs[0].completed_at) {
    throw 'The selected artifact is unverified for this publication job and attempt.'
}

$run.head_sha
