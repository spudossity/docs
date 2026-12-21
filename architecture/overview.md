# Architecture Overview

## Target Platform Stack

- **Cloud:** Microsoft Azure (`eastus2`, personal subscription)
- **IaC:** OpenTofu + Terragrunt (`spudossity/infra`)
- **CI/CD & Releases:** GitHub Actions reusable workflows (`spudossity/actions`) + SemVer via `release-please`
- **Planned Workload Layer:** Azure Kubernetes Service (AKS), Argo CD (GitOps), Microsoft Foundry (AI models)

## Infrastructure Topology (`spudossity/infra`)

`spudossity/infra` separates reusable OpenTofu modules from live Terragrunt stacks:

```text
modules/
├── resource-group/          # azurerm_resource_group (environment: shared|dev|staging|prod)
└── container-registry/      # azurerm_container_registry (Basic default, admin_enabled=false)

live/
├── _envcommon/
│   └── resource-group.hcl   # multi-environment unit definition
├── shared/                  # cross-environment singletons (spudossity/infra#10, PR #11)
│   ├── env.hcl
│   ├── resource-group/      # rg-infra-shared
│   └── container-registry/  # crspudossity (shared ACR across all envs)
└── dev/                     # per-environment stack
    ├── env.hcl
    └── resource-group/      # rg-infra-dev (live)
```

- **Boundary rule:** `live/_envcommon/` holds units instantiated across multiple environments (`resource-group`, future `aks`, networking). `live/shared/` holds cross-environment singletons (`container-registry`, future DNS zones, shared Key Vault).
- **Cross-env consumption:** Per-environment stacks reference shared outputs via Terragrunt `dependency` blocks pointing to `../../shared/<unit>`.
- **Current Azure state:** `rg-infra-dev` is live under `live/dev/resource-group/tofu.tfstate`. The legacy per-env `crspudossitydev` registry was destroyed cleanly via OpenTofu (`Deploy dev` run `50852869016`), and `live/shared/` (`rg-infra-shared`, `crspudossity`) is merged on `main` (PR `#11`), ready to apply once the `shared` GitHub Environment and Entra federated credential are configured.

## Remote State & Azure OIDC

- **State backend (`root.hcl`):** Azure Blob Storage (`azurerm` backend) using OIDC (`use_oidc = true`, `use_azuread_auth = true`).
  - Resource group: `rg-tfstate-dev`
  - Storage account: `stspudossitytfstatedev`
  - Container: `tfstate`
  - Key pattern: `${path_relative_to_include()}/tofu.tfstate` (e.g., `live/dev/resource-group/tofu.tfstate`, `live/shared/container-registry/tofu.tfstate`)
- **Authentication:** Passwordless GitHub Actions OIDC via an Azure Entra App Registration (`Contributor` on subscription, `Storage Blob Data Contributor` on `stspudossitytfstatedev`).
  - Federated credentials are scoped per GitHub Environment: `repo:spudossity/infra:environment:<env>` (`dev` is live; `shared` is required before `Deploy shared` runs).
  - Each GitHub Environment stores `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` (secrets) and `TF_STATE_RESOURCE_GROUP`, `TF_STATE_STORAGE_ACCOUNT` (variables).

## CI/CD & Release Pipeline (`spudossity/actions`)

All workflow callers pin `spudossity/actions` and third-party actions to full commit SHAs.

| Workflow | Trigger | Behavior |
| --- | --- | --- |
| `tofu-verify.yml` | PRs & pushes to `main` | Offline `tofu fmt`, `terragrunt hcl fmt/validate`, `tofu validate`, `tofu test` (mocked `azurerm` provider), `tflint --recursive`, `trivy config` (fails on `HIGH,CRITICAL`). |
| `tofu-deploy.yml` | Push to `main` (`plan`) / manual `workflow_dispatch` (`plan`, `apply`, or single-unit `destroy` in `v0.3.0`) | Preflight skips `plan` cleanly if environment secrets/vars are unset; fails fast on `apply`/`destroy`. Runs `azure/login` + `terragrunt run --all` (or single-unit `destroy` when `target-unit` is provided). |
| `release.yml` | Push to `main` | `googleapis/release-please-action` opens and updates human-gated SemVer Release PRs and GitHub Releases. |
