# OpsForge development workflow

Start each phase by stating its proposed Git branch and final commit message. Write documentation, code comments, branch names, and commit messages in English. Follow the repository-level [agent instructions](../AGENTS.md).

1. **Planning prompt** — State the phase goal, execution mode, approved context, and scope boundaries.
2. **Repository inspection** — Read the existing files, branch, HEAD, working tree, and Git index.
3. **Implementation plan** — Describe the intended changes, decisions, verification, and acceptance criteria. Keep the repository read-only during planning.
4. **Human review and approval** — Resolve review feedback and obtain explicit approval before implementation. Obtain separate approval for scope expansion.
5. **Implementation** — Make only the approved changes. Deployments, remote infrastructure changes, and creation of paid resources require separate authorization.
6. **Automated verification** — Run checks relevant to the change and compare the actual scope and Git state with the approved baseline.
7. **Implementation report** — Include changed files, decisions, verification commands, results, failed or unexecuted checks, and remaining assumptions. Keep secrets out of the report.
8. **Code review and corrections** — Review the tracked diff and any new files, address findings within scope, and rerun affected checks.
9. **Learning and failure experiments** — Record what the phase demonstrates and, where relevant, run controlled experiments in an authorized test environment.
10. **Manual Git integration** — After review and verification, the repository owner stages, commits, pushes, and merges the work.
