# Architecture Overview

Generated inventory tables (repos, Terragrunt units, modules, Argo CD apps, mirrored images, pinned actions): [inventory.md](inventory.md).

## Platform Stack

- **Cloud:** Microsoft Azure (`eastus2`, personal subscription)
- **IaC:** OpenTofu + Terragrunt (`spudossity/infra`)
- **CI/CD & Releases:** GitHub Actions reusable workflows (`spudossity/actions`) + SemVer via `release-please`
- **Compute & GitOps Layer (Live):** Azure Kubernetes Service (`aks-infra-dev`, Free tier, `3 × Standard_D2s_v5`, `max_pods = 110`, Azure CNI Overlay + Cilium, weekday scheduled stop/start) + self-managed HA Argo CD (`argo-cd-10.20.12`, `v3.6.7`, `ClusterIP`-only, `root` app-of-apps) in `spudossity/gitops`, pulling from `crspudossity` via kubelet `AcrPull` ([ADR 0002](decisions/0002-compute-aks-argocd.md))
- **AI Models (Planned):** Microsoft Foundry

## Infrastructure Topology (`spudossity/infra`)

`spudossity/infra` separates reusable OpenTofu modules from live Terragrunt stacks:

```text
modules/
├── resource-group/          # azurerm_resource_group (environment: shared|dev|staging|prod)
├── container-registry/      # azurerm_container_registry (Basic default, admin_enabled=false)
└── aks/                     # azurerm_kubernetes_cluster + outbound PIP + UAI + kubelet AcrPull

live/
├── _envcommon/
│   ├── resource-group.hcl   # multi-environment unit definition
│   └── aks.hcl              # multi-environment AKS unit (depends on ../resource-group & ../../shared/container-registry)
├── shared/                  # cross-environment singletons (spudossity/infra#10, PR #11)
│   ├── env.hcl
│   ├── resource-group/      # rg-infra-shared (live)
│   └── container-registry/  # crspudossity / crspudossity.azurecr.io (live, Basic SKU)
└── dev/                     # per-environment stack
    ├── env.hcl
    ├── resource-group/      # rg-infra-dev (live)
    └── aks/                 # aks-infra-dev (live, 3 × Standard_D2s_v5)
```

- **Boundary rule:** `live/_envcommon/` holds units instantiated across multiple environments (`resource-group`, `aks`, future networking). `live/shared/` holds cross-environment singletons (`container-registry`, future DNS zones, shared Key Vault).
- **Cross-env consumption:** Per-environment stacks reference shared outputs via Terragrunt `dependency` blocks pointing to `../../shared/<unit>` (for example, `live/_envcommon/aks.hcl` wires `aks-infra-dev` kubelet `AcrPull` to `../../shared/container-registry`).
- **Current Azure state (`eastus2`):**
  - `rg-infra-shared` and `crspudossity` (`crspudossity.azurecr.io`, Basic SKU) are live (`Deploy shared` run `50867401262`). The legacy per-env `crspudossitydev` registry was destroyed via OpenTofu (`Deploy dev` run `50852869016`).
  - `rg-infra-dev` and `aks-infra-dev` are live (`spudossity/infra` PRs `#27`, `#28`, `#30`, `#32`; live apply run `50890376858`):
    - **Control plane:** AKS Free tier, OIDC issuer + Workload Identity enabled, RBAC enabled.
    - **Node pool (`system`):** `3 × Standard_D2s_v5`, `max_pods = 110`, `64 GiB` Managed OS disk, in-place rotation via `temporary_name_for_rotation = "systemtmp"`.
    - **Networking:** Azure CNI Overlay with Cilium data plane and network policy, Standard Load Balancer, static outbound Public IP `pip-aks-infra-dev-outbound` (`172.206.26.122`, zone `1`).
    - **Identity & ACR:** User-assigned cluster identity `id-aks-infra-dev` (`Network Contributor` on the outbound PIP) and kubelet identity granted `AcrPull` on `crspudossity`.
    - **Power schedule:** `.github/workflows/aks-schedule.yml` runs idempotent `az aks start` at `13:17 UTC` (08:17 EST / 09:17 EDT) and `az aks stop` at `23:23 UTC` (18:23 EST / 19:23 EDT) Monday–Friday, plus manual `workflow_dispatch` (`start`, `stop`, `status`).

## GitOps & Argo CD (`spudossity/gitops`)

`spudossity/gitops` owns cluster bootstrap, platform add-ons, policy guardrails, observability, and declarative workload delivery (`spudossity/gitops` `main` @ `64354a77`):

```text
.github/workflows/
├── bootstrap-argocd.yml     # workflow_dispatch OIDC + kubelogin Helm bootstrap & root-app apply (supports dry_run)
├── ci.yml                   # Helm/Kustomize render, Application/AppProject validation, ACR mirror check, Gatekeeper + gator
└── mirror-images.yml        # az acr import from mirror/images.yaml into crspudossity.azurecr.io
bootstrap/argocd/
└── values.yaml              # Shared Helm values for bootstrap and self-managed argocd Application
clusters/aks-eastus2-01/     # Region-numbered AKS cluster key (platform add-ons decoupled from workload envs)
├── root-app.yaml            # Root app-of-apps syncing */apps/*.yaml recursively
├── platform/
│   ├── projects/            # AppProjects (platform, apps, default)
│   └── apps/                # Env-free platform Applications (argocd, argocd-network-policy, projects, gatekeeper*, cert-manager, otel-*)
└── dev/
    ├── namespaces/          # Workload namespaces (<app>-dev)
    └── apps/                # dev-namespaces Application + dev-workloads ApplicationSet
apps/<addon>/                # Platform add-ons: base/ + cluster-scoped overlays/aks-eastus2-01/
workloads/<app>/             # App workloads: base/ + cluster+env-scoped overlays/aks-eastus2-01/<env>/
mirror/
└── images.yaml              # Allowlist of upstream platform images mirrored to crspudossity.azurecr.io/mirror/...
scripts/
├── validate-applications.py # CRD schema + AppProject policy invariant checks
├── check-image-mirror.py    # Enforces ACR mirror allowlist on apps/ and pinned ACR tags on workloads/
├── check-gatekeeper.py      # Verifies webhook failurePolicy: Ignore & system-namespace exemptions
└── check-gator.py           # Evaluates rendered workloads against Gatekeeper policies via gator v3.24.0
```

- **Cluster vs. environment boundary (`spudossity/gitops#56`, PR `#71`):** Platform add-ons are cluster-scoped under `clusters/<cluster>/platform/apps/` with overlays in `apps/<addon>/overlays/<cluster>/` (no `dev-` prefix or env coupling). Application workloads are cluster+env-scoped under `clusters/<cluster>/<env>/apps/` with overlays in `workloads/<app>/overlays/<cluster>/<env>/` and `<app>-<env>` namespaces. `clusters/aks-eastus2-01/root-app.yaml` (`root`) syncs `*/apps/*.yaml` recursively across both `platform/apps` and every `<env>/apps`.
- **Argo CD HA topology (`argocd` namespace, sync wave `0`):**
  - Helm chart `argo/argo-cd` `10.20.12` (`v3.6.7`), `ClusterIP`-only (access via `kubectl port-forward svc/argocd-server -n argocd 8080:443`).
  - `dex` disabled; `notifications-controller` enabled (`argocd-notifications-secret` managed out-of-band); Redis HA configured with `podManagementPolicy: Parallel` (`spudossity/gitops#55`, PR `#63`).
  - Isolated by 5 explicit Ingress `NetworkPolicy` rules in `apps/argocd-network-policy/` (including `argocd-allow-metrics-observability` for Prometheus scrapes from `observability`).
- **Policy enforcement & ACR-only pulls (sync waves `1`–`2`):**
  - OPA Gatekeeper `v3.24.0` (`failurePolicy: Ignore` + system namespace exemptions for `az aks stop`/`start` safety) with 10 baseline constraints: `K8sAllowedRepos` (`crspudossity.azurecr.io/`) and `K8sBlockLoadBalancer` in `deny`; 8 constraints (`psp-*`, `disallowed-tags`, `container-resources`) in `warn`.
  - All 11 platform images are mirrored to `crspudossity.azurecr.io/mirror/...` via `mirror/images.yaml` and verified in PR CI alongside `gator` `v3.24.0`.
- **Observability stack (`spudossity/gitops#3`, PRs `#54` & `#62`, sync waves `1`–`4`):**
  - `cert-manager` `v1.22.0` (wave `1`, `cert-manager` namespace) + `opentelemetry-operator` `v0.165.0` (wave `2`, `opentelemetry-operator-system` namespace, both `ServerSideApply=true` with webhook `failurePolicy: Ignore`).
  - `otel-backend` (`grafana/otel-lgtm:0.44.0`, `ClusterIP`, wave `3`) and 2-tier `otel-collector` (`opentelemetry-collector-contrib:0.167.0` — `otel-collector-agent` DaemonSet + `otel-collector-cluster` Deployment, wave `4`) in the `observability` namespace.
- **Workloads (`dev-workloads` `ApplicationSet`, sync wave `5`):**
  - Discovers `workloads/*/overlays/aks-eastus2-01/dev` with Go `path.Match`-compatible exclusion `workloads/_*/overlays/*/*` (`spudossity/gitops#61`, PR `#64`), generating `dev-<app>` `Application`s targeting namespace `<app>-dev`.

## Remote State & Azure OIDC

- **Per-environment state backend (`root.hcl` + `live/<env>/env.hcl`):** Azure Blob Storage (`azurerm` backend) using OIDC (`use_oidc = true`). `root.hcl` resolves `state_resource_group`, `state_storage_account`, and `state_container` (defaulting to `tfstate`) authoritatively from each unit's own `live/<env>/env.hcl` (`spudossity/infra#22`, PR `#23`), failing fast if an `env.hcl` is incomplete or invalid, and falling back to `TF_STATE_*` env vars only when `root.hcl` is evaluated without an `env.hcl`. This ensures cross-env Terragrunt `dependency` blocks (`../../shared/<unit>`) always read from the dependency's own storage account rather than the active workflow's env vars.
  - Key pattern: `${path_relative_to_include()}/tofu.tfstate`

| Environment | Resource Group | Storage Account | Container |
| --- | --- | --- | --- |
| `shared` | `rg-tfstate-shared` | `stspudossitytfshared` | `tfstate` |
| `dev` | `rg-tfstate-dev` | `stspudossitytfstatedev` | `tfstate` |

- **Authentication:** Passwordless GitHub Actions OIDC via an Azure Entra App Registration (`Contributor` on subscription, `Storage Blob Data Contributor` on `stspudossitytfstatedev` and `stspudossitytfshared`).
  - Federated credentials are scoped per GitHub Environment (`dev` and `shared` on `spudossity/infra`, and `dev` on `spudossity/gitops` for Argo CD bootstrap).
  - Each `spudossity/infra` GitHub Environment stores `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` (secrets) and `TF_STATE_RESOURCE_GROUP`, `TF_STATE_STORAGE_ACCOUNT` (variables, checked by `tofu-deploy.yml` preflight). Caller workflows (`deploy-dev.yml`, `deploy-shared.yml`) pass those three secrets explicitly rather than using `secrets: inherit`.

## CI/CD & Release Pipeline (`spudossity/actions`)

All workflow callers pin `spudossity/actions` and third-party actions to full commit SHAs. `actions/setup-iac/action.yml` is the single source of truth for OpenTofu, Terragrunt, and TFLint version defaults; reusable workflows default those inputs to `''` and delegate to `setup-iac`.

| Workflow | Trigger | Behavior |
| --- | --- | --- |
| `tofu-verify.yml` | PRs & pushes to `main` | Offline `tofu fmt`, `terragrunt hcl fmt/validate`, `tofu validate`, `tofu test` (mocked `azurerm` provider), `tflint --recursive`, `trivy config` (fails on `HIGH,CRITICAL`). |
| `tofu-deploy.yml` | Push to `main` (`plan`) / manual `workflow_dispatch` (`plan`, `apply`, or `destroy`) | Preflight skips `plan` cleanly if environment secrets/vars are unset; fails fast on `apply`/`destroy`. Runs `azure/login` + Terragrunt; `apply` saves and applies an exact plan (`-out=...`). `unit` is optional on `plan`/`apply` (single-unit bootstrap or targeted runs) and required on `destroy`. |
| `release.yml` | Push to `main` | `googleapis/release-please-action` opens and updates human-gated SemVer Release PRs and GitHub Releases. |
