#requires -Version 7.5
[CmdletBinding(DefaultParameterSetName = 'Scheduled')]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9-]+/OpsForge\z')][string]$Repository,
    [Parameter(Mandatory)][long]$RepositoryId,
    [Parameter(Mandatory, ParameterSetName = 'Manual')][ValidatePattern('\A[1-9][0-9]{0,18}\z')][string]$RunId,
    [Parameter(Mandatory, ParameterSetName = 'Manual')][ValidatePattern('\A[1-9][0-9]{0,8}\z')][string]$Attempt,
    [Parameter(Mandatory, ParameterSetName = 'Manual')][ValidatePattern('\A[1-9][0-9]{0,18}\z')][string]$ArtifactId
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../deployment/GitHubRelease.Common.ps1')
$confirm = Join-Path $PSScriptRoot '../deployment/Confirm-PublishedRelease.ps1'
$scheduled = $PSCmdlet.ParameterSetName -eq 'Scheduled'
if ($scheduled) {
    $recent = Read-GitHubMetadata 'workflows/ci.yml/runs?branch=main&event=push&status=success&per_page=30'
    $runs = @($recent.workflow_runs | Where-Object {
        $_.repository.id -eq $RepositoryId -and $_.head_repository.id -eq $RepositoryId -and
        $_.repository.fork -eq $false -and $_.head_repository.fork -eq $false -and
        $_.head_branch -ceq 'main' -and $_.event -ceq 'push' -and $_.conclusion -ceq 'success' -and
        $_.status -ceq 'completed' -and $_.created_at -and
        [string]$_.id -cmatch '\A[1-9][0-9]{0,18}\z' -and [string]$_.run_attempt -cmatch '\A[1-9][0-9]{0,8}\z'
    } | Sort-Object -Descending -Property { [datetimeoffset]$_.created_at }, { [long]$_.id })
    foreach ($run in $runs) {
        $jobs = Read-GitHubMetadata "runs/$($run.id)/attempts/$($run.run_attempt)/jobs?per_page=100"
        if ($jobs.total_count -ne @($jobs.jobs).Count) { throw 'Incomplete staging job evidence.' }
        $staging = @($jobs.jobs | Where-Object name -CEQ 'Verify published release in temporary staging')
        if ($staging.Count -ne 1 -or $staging[0].conclusion -cne 'success' -or $staging[0].status -cne 'completed') { continue }
        $RunId = [string]$run.id
        $Attempt = [string]$run.run_attempt
        break
    }
    if (!$RunId) { throw 'No verified main release in the 30 most recent successful CI runs.' }
    $name = "opsforge-release-$RunId-$Attempt"
    $evidence = Read-GitHubMetadata "runs/$RunId/artifacts?per_page=100&name=$name"
    $artifacts = @($evidence.artifacts | Where-Object name -CEQ $name)
    if ($artifacts.Count -ne 1 -or $artifacts[0].expired -ne $false) {
        throw 'The most recent verified release manifest is missing, expired or ambiguous.'
    }
    $ArtifactId = [string]$artifacts[0].id
}

$sha = & $confirm -Repository $Repository -RepositoryId $RepositoryId -RunId $RunId -Attempt $Attempt -ArtifactId $ArtifactId -RequireStagingVerification:$scheduled
[pscustomobject]@{ RunId = $RunId; Attempt = $Attempt; ArtifactId = $ArtifactId; CommitSha = $sha }
