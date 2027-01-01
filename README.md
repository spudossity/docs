# spudossity/docs

System architecture, infrastructure, CI/CD, and operational documentation for the `spudossity` organization.

Maintained continuously by **Architect** (`spudossity-architect[bot]`) as changes ship across org repositories.

## Repository Map

| Repository | Visibility | Purpose | Latest Release |
| --- | --- | --- | --- |
| [`spudossity/.github`](https://github.com/spudossity/.github) | Public | Org-wide issue templates, cross-repo parent tracking issues, and the Renovate org preset (`default.json`) | — |
| [`spudossity/actions`](https://github.com/spudossity/actions) | Public | Reusable GitHub Actions workflows (`tofu-verify`, `tofu-deploy`, `release`) and `setup-iac` composite action | `v0.3.0` |
| [`spudossity/infra`](https://github.com/spudossity/infra) | Public | Azure Infrastructure as Code (OpenTofu + Terragrunt) | `v0.3.0` |
| [`spudossity/gitops`](https://github.com/spudossity/gitops) | Public | Argo CD HA bootstrap, app-of-apps, and cluster GitOps manifests | — |
| [`spudossity/agent-framework`](https://github.com/spudossity/agent-framework) | Public | `.NET 10` multi-agent framework (Temporal + A2A + MCP): `AgentSdk`, `orchestrator`, `specialist`, `cluster-meta`, `mcp-gateway`, `agent-registry` | `v0.1.0` |
| [`spudossity/games`](https://github.com/spudossity/games) | Public | Games hub and Sudoku, one installable offline PWA served at `/games/` (planned; see [design](architecture/designs/games.md)) | — |
| [`spudossity/docs`](https://github.com/spudossity/docs) | Public | System documentation and Architecture Decision Records (ADRs) | — |

## Contents

- [System Inventory](architecture/inventory.md) — Auto-generated tables of repos and releases, Terragrunt units, OpenTofu modules, Argo CD apps, mirrored ACR images, and pinned workflow actions.
- [Architecture Overview](architecture/overview.md) — Azure topology, Terragrunt layout, AKS + Argo CD HA GitOps, remote state, OIDC, CI/CD, and release model.
- [Architecture Decision Records](architecture/decisions/) — Short numbered decisions (`NNNN-short-title.md`) capturing Context, Decision, and Consequences:
  - [0001: Shared Cross-Environment Stack (`live/shared/`)](architecture/decisions/0001-shared-cross-env-stack.md)
  - [0002: Dev Compute on AKS + Argo CD](architecture/decisions/0002-compute-aks-argocd.md)
- [Games design](architecture/designs/games.md) — Games hub and Sudoku PWA, the `games` domain, the `/games/` route and removal. See the [overview](architecture/overview.md#games-spudossitygames).
- [Design Template](architecture/designs/TEMPLATE.md) — Template for feature design docs.
- [Dev Team Workflow](operations/dev-team-workflow.md) — Board flow, bot identities, SHA-pinning policy, and external review issue intake.
- [Dependency Steward](operations/dependency-steward.md) — Renovate PR triage, ACR mirror checks, Temporal Schedule, configuration, and operations.
