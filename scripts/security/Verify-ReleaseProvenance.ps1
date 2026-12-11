#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][string]$Repository,
    [string]$ExpectedCommitSha,
    [string]$ExpectedRunId,
    [string]$ExpectedRunAttempt,
    # Hosted callers must authenticate the historical manifest through Confirm-PublishedRelease first.
    [switch]$AllowLegacy
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$release = & (Join-Path $PSScriptRoot '../deployment/Read-ReleaseManifest.ps1') -Path $Manifest -Repository $Repository -ExpectedCommitSha $ExpectedCommitSha -ExpectedRunId $ExpectedRunId -ExpectedRunAttempt $ExpectedRunAttempt

if ($AllowLegacy) {
    $legacyCutoff = '868fccd27f752000addd8dc0aa1c808b82376059'
    git merge-base --is-ancestor $release.CommitSha $legacyCutoff 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host 'Historical release: trusted publication and digest policy applies.'
        return
    }
    if ($LASTEXITCODE -ne 1) { throw 'Cannot establish the historical release boundary from the Git history.' }
}

$workflow = "$Repository/.github/workflows/ci.yml"
$invocation = "https://github.com/$Repository/actions/runs/$($release.RunId)/attempts/$($release.RunAttempt)"
foreach ($role in 'api', 'web', 'migrate') {
    $reference = $release.Images[$role]
    $name, $digest = $reference.Split('@')
    $options = @("oci://$reference", '--repo', $Repository, '--signer-workflow', $workflow,
        '--source-ref', 'refs/heads/main', '--source-digest', $release.CommitSha,
        '--signer-digest', $release.CommitSha, '--deny-self-hosted-runners', '--format', 'json')
    foreach ($predicate in 'https://slsa.dev/provenance/v1', 'https://cyclonedx.org/bom') {
        $raw = gh attestation verify @options --predicate-type $predicate
        if ($LASTEXITCODE -ne 0) { throw "Required attestation rejected or unavailable for $role ($predicate)." }
        $verified = $false
        foreach ($entry in @(($raw -join "`n") | ConvertFrom-Json -AsHashtable)) {
            $statement = $entry.verificationResult.statement
            if ($statement.predicateType -cne $predicate) { continue }
            $match = @($statement.subject | Where-Object { $_.name -ceq $name -and "sha256:$($_.digest.sha256)" -ceq $digest })
            if ($match.Count -ne 1) { continue }
            if ($predicate -eq 'https://slsa.dev/provenance/v1' -and (
                $statement.predicate.runDetails.metadata.invocationId -cne $invocation -or
                $statement.predicate.buildDefinition.internalParameters.github.event_name -cne 'push')) { continue }
            $verified = $true
            break
        }
        if (!$verified) { throw "Attestation subject or publication identity mismatch for $role ($predicate)." }
    }
    Write-Host "Verified repository provenance and SBOM attestation for $role."
}
