# Architecture Overview

## Target Platform Stack

- **Cloud:** Microsoft Azure (`eastus2`, personal subscription)
- **IaC:** OpenTofu + Terragrunt (`spudossity/infra`)
- **CI/CD & Releases:** GitHub Actions reusable workflows (`spudossity/actions`) + SemVer via `release-please`
- **Compute & Workload Layer (Planned):** Azure Kubernetes Service (AKS, Free tier, single 8 GiB dev node with scheduled stop/start) + Argo CD (GitOps), pulling from `crspudossity` ([ADR 0002](decisions/0002-compute-aks-argocd.md)); Microsoft Foundry (AI models)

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
│   ├── resource-group/      # rg-infra-shared (live)
│   └── container-registry/  # crspudossity / crspudossity.azurecr.io (live, Basic SKU)
└── dev/                     # per-environment stack
    ├── env.hcl
    └── resource-group/      # rg-infra-dev (live)
```

- **Boundary rule:** `live/_envcommon/` holds units instantiated across multiple environments (`resource-group`, future `aks`, networking). `live/shared/` holds cross-environment singletons (`container-registry`, future DNS zones, shared Key Vault).
- **Cross-env consumption:** Per-environment stacks reference shared outputs via Terragrunt `dependency` blocks pointing to `../../shared/<unit>`.
- **Current Azure state:** `rg-infra-shared` and `crspudossity` (`crspudossity.azurecr.io`, Basic SKU) are live in `eastus2` (`Deploy shared` run `50867401262`), and `rg-infra-dev` is live in `eastus2`. The legacy per-env `crspudossitydev` registry was destroyed cleanly via OpenTofu (`Deploy dev` run `50852869016`).

## Remote State & Azure OIDC

- **Per-environment state backend (`root.hcl` + `live/<env>/env.hcl`):** Azure Blob Storage (`azurerm` backend) using OIDC (`use_oidc = true`). `root.hcl` resolves `state_resource_group`, `state_storage_account`, and `state_container` (defaulting to `tfstate`) authoritatively from each unit's own `live/<env>/env.hcl` (`spudossity/infra#22`, PR `#23`), failing fast if an `env.hcl` is incomplete or invalid, and falling back to `TF_STATE_*` env vars only when `root.hcl` is evaluated without an `env.hcl`. This ensures cross-env Terragrunt `dependency` blocks (`../../shared/<unit>`) always read from the dependency's own storage account rather than the active workflow's env vars.
  - Key pattern: `${path_relative_to_include()}/tofu.tfstate`

| Environment | Resource Group | Storage Account | Container |
| --- | --- | --- | --- |
| `shared` | `rg-tfstate-shared` | `stspudossitytfshared` | `tfstate` |
| `dev` | `rg-tfstate-dev` | `stspudossitytfstatedev` | `tfstate` |

- **Authentication:** Passwordless GitHub Actions OIDC via an Azure Entra App Registration (`Contributor` on subscription, `Storage Blob Data Contributor` on `stspudossitytfstatedev` and `stspudossitytfshared`).
  - Federated credentials are scoped per GitHub Environment (`dev` and `shared` are both live).
  - Each GitHub Environment stores `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` (secrets) and `TF_STATE_RESOURCE_GROUP`, `TF_STATE_STORAGE_ACCOUNT` (variables, checked by `tofu-deploy.yml` preflight). Caller workflows (`deploy-dev.yml`, `deploy-shared.yml`) pass those three secrets explicitly rather than using `secrets: inherit`.

## CI/CD & Release Pipeline (`spudossity/actions`)

All workflow callers pin `spudossity/actions` and third-party actions to full commit SHAs. `actions/setup-iac/action.yml` is the single source of truth for OpenTofu, Terragrunt, and TFLint version defaults; reusable workflows default those inputs to `''` and delegate to `setup-iac`.

| Workflow | Trigger | Behavior |
| --- | --- | --- |
| `tofu-verify.yml` | PRs & pushes to `main` | Offline `tofu fmt`, `terragrunt hcl fmt/validate`, `tofu validate`, `tofu test` (mocked `azurerm` provider), `tflint --recursive`, `trivy config` (fails on `HIGH,CRITICAL`). |
| `tofu-deploy.yml` | Push to `main` (`plan`) / manual `workflow_dispatch` (`plan`, `apply`, or `destroy`) | Preflight skips `plan` cleanly if environment secrets/vars are unset; fails fast on `apply`/`destroy`. Runs `azure/login` + Terragrunt; `apply` saves and applies an exact plan (`-out=...`). `unit` is optional on `plan`/`apply` (single-unit bootstrap or targeted runs) and required on `destroy`. |
| `release.yml` | Push to `main` | `googleapis/release-please-action` opens and updates human-gated SemVer Release PRs and GitHub Releases. |
