# OpsForge agent instructions

## Project priorities

- OpsForge is a public .NET and React portfolio project for learning and demonstrating software delivery and operations. Keep the incident dashboard small. Favor operational learning, simplicity, and evidence over architectural complexity.
- Write project documentation, code comments, branch names, and commit messages in English.

## Execution and approval

- In planning-only mode, inspect the repository in read-only mode and return a plan. Do not create, edit, delete, or rename files.
- Start implementation only after explicit human approval. Follow the approved scope and obtain separate approval before expanding it.
- Git mutations require explicit authorization from the repository owner. The owner handles branch changes, staging, commits, pushes, and merges by default. Read-only Git inspection is allowed.
- Obtain separate authorization before deploying, modifying remote infrastructure, or creating paid cloud resources. Approval to edit repository files does not authorize those actions.

## Dependencies, security, and documentation

- Justify new dependencies and use controlled toolchain versions and reproducible restores where applicable. Track the lockfiles required by the project and review dependency updates.
- Never commit actual secrets or credentials. Keep actual secret and credential values out of documentation, examples, logs, reports, and verification output. Use safe placeholders in examples and redact sensitive values from output. Use credentials only through secure mechanisms appropriate to the environment, with least privilege, and for separately authorized operations.
- Keep documentation aligned with actual behavior. Distinguish implemented capabilities, approved principles, proposals, and deferred decisions. Verify access controls before exposing a public environment with write operations.

## Verification and reporting

- Run relevant verification after implementation and check the file list and Git state against the approved scope.
- Report changed files, important decisions, verification commands and actual outcomes, known limitations, and unresolved assumptions. Explicitly identify failed or unexecuted checks and explain why. Support completion claims with evidence.
