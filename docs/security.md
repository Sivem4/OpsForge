# Software supply chain security

Phase 8 adds checks before merge, before publication and after publication. The objective of shift-left security is to surface actionable issues while changes are still small. A lockfile records the resolved direct and transitive dependencies. A digest identifies exact bytes. Both improve reproducibility and still require vulnerability review and verification of where artifacts came from.

## What is checked

| Control | Scope | Result |
| --- | --- | --- |
| Source dependency analysis (SCA) | The API and test NuGet lockfiles and the frontend npm lockfile, including development packages | Trivy reports each locked name and version. CI compares the reported inventory to the lock before applying the gate. Locked restore and `npm ci` remain in the build jobs. |
| Secret scanning | Tracked files in the checked-out tree, using pinned Trivy and built-in rules | The job fails on findings and uploads only a count. Raw matches stay in the temporary directory and are removed after the scan. The job covers neither history nor files outside the checkout. Built-in rules can miss custom secret formats. |
| Static analysis (SAST) | CodeQL analyzes C# and JavaScript/TypeScript in a separate workflow on public repositories | The no-build analysis uses security-extended queries. Review findings in code scanning. This workflow has only the extra permission needed to report alerts. |
| Runtime image SCA | The three verified API, Web and Migrator images | The release gate requires a complete Trivy report with OS inventory. Any Critical or any High with a fix blocks publication. Scanner or validation errors also block it. |
| CycloneDX SBOM | One inventory per exact verified image | The release job validates each document and requires packaged OS inventory. `security-evidence.json` maps each SBOM checksum to its published digest, commit and workflow attempt. All four files are retained for 30 days. |

The source and image vulnerability gates use the same severity rules. High findings without a reported fix and lower-severity findings remain visible for triage. The scanner can miss dependencies absent from its advisory database or package analyzers. The runtime SBOM can identify OS packages and published application metadata where supported. Bundled JavaScript may lack names and versions. Build and test dependencies are assessed through the checked-in lockfiles. The separately deployed SQL Server image keeps its reviewed digest and sits outside the three release scans, SBOMs and attestations. Review its server and OS advisories separately.

## Release identity and provenance

The established version 1 release manifest continues to identify the three GHCR digests. OCI labels describe the image; a signed attestation binds the digest to a claim and a verified workflow identity. The trusted-main publication job uses GitHub OIDC for short-lived signing identity. It creates provenance after digest verification and a separate SBOM attestation for each image. The job uploads the release manifest only after these steps succeed. A failed signing step can leave already-pushed objects in GHCR. Treat them as incomplete and rerun the full CI with its new attempt identity.

Automated staging requires both predicates for each digest. The GitHub CLI checks repository, trusted workflow path, main ref, source and signer commits, and GitHub-hosted runner identity. The verifier then checks each signed subject and requires the provenance invocation to match the publication run and attempt from the validated manifest. GitHub stores the attestations in the repository's attestation service. Version 1 manifests do not opt out of this policy.

Historical releases through the Phase 7 merge `868fccd27f752000addd8dc0aa1c808b82376059` remain eligible for the selected-release workflows after the existing trusted publication and digest checks. Those workflows prove that the selected commit is at or before that boundary by Git ancestry. Newer or unrelated commits require signed evidence. Recovery still requires the separate application and schema checks in the [rollback drill](development.md#verify-deployment-and-rollback). For local use, obtain the manifest from its trusted run. Verify a Phase 8+ manifest before manually deploying or using it for a local drill:

```powershell
pwsh -NoProfile -File ./scripts/security/Verify-ReleaseProvenance.ps1 -Repository Sivem4/OpsForge -Manifest ./release-manifest.json
```

Use an authenticated GitHub CLI and authorized GHCR login if needed. Public repository visibility allows CodeQL and repository artifact attestations without buying GitHub Code Security. The workflow checks repository visibility. Private operation requires a separate capability decision. Review existing default CodeQL setup before enabling the checked-in advanced workflow, and consider enabling private vulnerability reporting and branch rules for the CI Gate. Review workflow changes before merging, including dependency bot PRs. [GitHub security features](https://docs.github.com/en/code-security/getting-started/github-security-features) · [Artifact attestations](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations)

## Reassess a published release

**Reassess published release vulnerabilities** runs on Tuesdays at 04:27 UTC or with manual input from `main`. Manual input identifies a trusted publication by run ID, attempt and exact manifest artifact ID. Scheduled runs examine up to 30 successful main CI runs ordered by creation time and run ID, and select the newest attempt with successful temporary staging. The selected publication and exact artifact are then verified. Missing, expired or ambiguous evidence fails the job. This avoids falling back to an older release when evidence for the selected one is missing. The job authenticates read-only and scans exact OCI digests with a fresh vulnerability database. It uploads the original manifest, JSON reports and scan outcome for 30 days. Policy findings and scanner or evidence failures have distinct statuses. Neither changes tags, deployments or database state. The schedule covers selected releases rather than every release or deployed copy.

For triage, identify the affected advisory, dependency and exact image or lockfile. Check the upstream notice, exploit conditions, the available fix, and affected releases or environments. Review patch options, rerun the locked build and publish through the normal gate. Record a disposition for remaining findings. A published digest never changes. If a finding affects a previously selected rollback target, reassess that target before relying on it. [Trivy package coverage](https://trivy.dev/docs/latest/coverage/language/dotnet/)

## Dependency maintenance

Dependabot checks NuGet from the solution root, including the local tool manifest. It groups EF Core minor and patch version updates and compatible npm development updates. Matching SDK image updates can be grouped across Dockerfile directories. These groups cover routine version updates. Regenerate and review both NuGet lockfiles with a solution-wide restore whenever EF Core changes, including when a grouped PR already has lockfile changes. Check exact version or SHA pins and scanner evidence before merging. [Dependabot options](https://docs.github.com/en/code-security/reference/supply-chain-security/dependabot-options-reference)

The scoped `version-update:semver-major` ignores defer routine major upgrades for EF Core, the EF CLI, selected frontend tooling and types, the .NET SDK image and Ubuntu. Dependabot's security-only updater disregards these semver update-type filters. An explicit `versions` ignore can still suppress a security update PR while its alert remains open. Review alerts separately and assess fixes that require a major upgrade. Keep normal CI and vulnerability scanning in place. [Dependabot security updates](https://docs.github.com/en/code-security/concepts/supply-chain-security/dependabot-security-updates)

Coordinate SDK updates across `global.json`, both SDK Dockerfile pins and the Linux builds. Coordinate Ubuntu base image changes with the dated snapshot, signed indexes and checksum-pinned migration packages. Review Alpine package pins, the SQL Server image and scanner versions and checksums separately. Dependabot coverage depends on the ecosystem and registry. [Dependabot ecosystem support](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories)
