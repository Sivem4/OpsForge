function Invoke-RollbackTransaction($Baseline, $Candidate, [bool]$InjectFailure) {
    $result = [ordered]@{
        project = $projectName
        baseline = "$($Baseline.CommitSha)/$($Baseline.RunId)/$($Baseline.RunAttempt)"
        candidate = "$($Candidate.CommitSha)/$($Candidate.RunId)/$($Candidate.RunAttempt)"
        imageReferences = @{ baseline = $Baseline.Images; candidate = $Candidate.Images }
        events = [Collections.Generic.List[string]]::new()
        attemptedRelease = $null
        verifiedActiveRelease = $null
        candidateStatus = 'NotAttempted'
        injectedFailure = $false
        rollbackEligibility = 'NotEvaluated'
        recovery = 'NotAttempted'
        dataPreserved = $null
        volumePreserved = $null
        cleanup = 'NotNeeded'
        verificationPassed = $false
    }
    $lock = $null
    $ownsStack = $false
    $safeToRemove = $false
    $stage = 'VerifyBaselineImages'
    try {
        $baselineIds = Get-DrillReleaseImages $Baseline
        $stage = 'AcquireProjectLock'
        $lock = Enter-DrillProjectLock $Baseline
        Assert-DrillProjectIsEmpty

        $stage = 'VerifyCandidateImagesAndMigrationArtifacts'
        $candidateIds = Get-DrillReleaseImages $Candidate
        $result.verifiedImageIds = @{ baseline = $baselineIds; candidate = $candidateIds }
        $result.rollbackEligibility = 'IncompatibleOrUnverifiedArtifacts'
        $baselineSignature = Get-DrillMigrationSignature $Baseline $baselineIds.migrate
        $candidateSignature = Get-DrillMigrationSignature $Candidate $candidateIds.migrate
        if ($baselineSignature -cnotmatch '\A[0-9a-f]{64}:[0-9a-f]{64}\z' -or
            $candidateSignature -cne $baselineSignature) {
            throw [IO.InvalidDataException]::new('Migration artifacts must match exactly.')
        }
        $result.rollbackEligibility = 'NotEvaluated'
        $result.migrationArtifactSha256 = @{
            sql = $baselineSignature.Split(':')[0]
            init = $baselineSignature.Split(':')[1]
        }

        $stage = 'DeployAndVerifyBaseline'
        $ownsStack = $true
        Start-DrillBaseline $Baseline $baselineIds
        $database = Get-DrillDatabase
        $result.sqlVolume = $database.Name
        Assert-ReleaseHttp $Baseline
        Assert-DrillApplication $Baseline $baselineIds
        $incident = New-DrillIncident
        Assert-DrillData $incident $database
        $result.incident = @{
            id = $incident.id
            title = $incident.title
            description = $incident.description
            status = $incident.status
            createdAtUtc = $incident.createdAtUtc
            updatedAtUtc = $incident.updatedAtUtc
        }
        $result.verifiedActiveRelease = $result.baseline
        $result.events.Add('BaselineVerified')

        $stage = 'FenceApplicationWrites'
        Stop-DrillApplication
        $result.verifiedActiveRelease = $null
        $result.attemptedRelease = $result.candidate
        $result.candidateStatus = 'Started'
        $result.events.Add('CandidateDeploymentStarted')
        $migration = $null
        try {
            $stage = 'CandidateMigration'
            $migration = Invoke-DrillMigration $Candidate $candidateIds.migrate $database
            $stage = 'CandidateVerification'
            Start-DrillApplication $Candidate $candidateIds
            Assert-ReleaseHttp $Candidate
            Assert-DrillApplication $Candidate $candidateIds
            $stage = 'CandidateDataPreservation'
            Assert-DrillData $incident $database
            $result.dataPreserved = $true
            $result.volumePreserved = $true
            if ($InjectFailure) {
                $result.injectedFailure = $true
                $stage = 'InjectedCandidateVerificationFailure'
                throw [InvalidOperationException]::new('Injected candidate verification failure.')
            }
            $result.candidateStatus = 'Accepted'
            $result.verifiedActiveRelease = $result.candidate
            $result.events.Add('CandidateVerified')
            $result.verificationPassed = $true
            $safeToRemove = $true
        } catch {
            $candidateError = $_.Exception
            $result.candidateStatus = 'Rejected'
            $result.candidateFailureStage = $stage
            $result.candidateFailureType = $candidateError.GetType().Name
            $result.dataPreserved = $null
            $result.volumePreserved = $null
            $result.events.Add('CandidateRejected')
            $recoveryClock = [Diagnostics.Stopwatch]::StartNew()
            $stage = 'EvaluateRollbackEligibility'
            $result.events.Add('RollbackEligibilityEvaluated')
            $result.rollbackEligibility = 'Unconfirmed'
            $result.serviceState = @(Get-DrillServiceState)
            Stop-DrillApplication
            if (!$migration) {
                $result.rollbackEligibility = 'MigrationUnconfirmed'
                throw
            }
            if ($candidateError -is [TimeoutException] -or $candidateError -is [IO.InvalidDataException]) {
                $result.rollbackEligibility = 'AmbiguousOrUntrustedState'
                throw
            }

            $result.rollbackEligibility = 'MigrationUnconfirmed'
            Assert-DrillMigration $Candidate $candidateIds.migrate $migration
            $result.rollbackEligibility = 'DatabaseUnhealthyOrChanged'
            $null = Get-DrillDatabase $database
            $result.rollbackEligibility = 'Eligible'
            $stage = 'RestoreBaseline'
            $result.recovery = 'Started'
            $result.events.Add('RollbackStarted')
            $null = Invoke-DrillMigration $Baseline $baselineIds.migrate $database
            Start-DrillApplication $Baseline $baselineIds
            Assert-ReleaseHttp $Baseline
            Assert-DrillApplication $Baseline $baselineIds
            Assert-DrillData $incident $database
            $result.dataPreserved = $true
            $result.volumePreserved = $true
            $result.verifiedActiveRelease = $result.baseline
            $result.recovery = 'BaselineRestoredAndVerified'
            $result.recoverySeconds = [Math]::Round($recoveryClock.Elapsed.TotalSeconds, 3)
            $result.events.Add('BaselineRestoredAndVerified')
            # A real candidate failure remains a failed drill even after a successful recovery.
            $result.verificationPassed = $result.injectedFailure
            $safeToRemove = $true
        }
    } catch {
        $result.failureStage = $stage
        $result.failureType = $_.Exception.GetType().Name
        $result.recovery = if ($result.recovery -eq 'Started') { 'Failed' } else { 'OperatorIntervention' }
        $result.verifiedActiveRelease = $null
        $result.events.Add('OperatorIntervention')
        if ($ownsStack) {
            $result.serviceState = @(Get-DrillServiceState)
            try { Stop-DrillApplication } catch { $result.writeFence = 'Unconfirmed' }
        }
    } finally {
        try {
            if ($ownsStack -and $safeToRemove) {
                Remove-DrillStack $database
                $result.cleanup = 'ProjectAndVolumeRemoved'
            } elseif ($ownsStack) {
                $result.cleanup = 'PreservedForInspection'
            }
        } catch {
            $result.cleanup = 'Failed'
            $result.cleanupFailure = 'ProjectOrVolumeUnconfirmed'
            $result.verificationPassed = $false
        } finally {
            if ($lock) {
                try { Exit-DrillProjectLock $lock } catch {
                    $result.cleanup = 'Failed'
                    $result.lockRelease = 'Unconfirmed'
                    $result.verificationPassed = $false
                }
            }
        }
    }
    [pscustomobject]$result
}
