# Architecture Overview

Generated inventory tables (repos, Terragrunt units, modules, Argo CD apps, mirrored images, pinned actions): [inventory.md](inventory.md).

## Platform Stack

- **Cloud:** Microsoft Azure (`eastus2`, personal subscription)
- **IaC:** OpenTofu + Terragrunt (`spudossity/infra`)
- **CI/CD & Releases:** GitHub Actions reusable workflows (`spudossity/actions`) + SemVer via `release-please`
- **Dependency Updates:** Self-hosted Renovate OSS `CronJob` on AKS, org preset `spudossity/.github/default.json`
- **Compute & GitOps Layer (Live):** Azure Kubernetes Service (`aks-infra-dev`, Free tier, `3 × Standard_D2s_v5`, `max_pods = 110`, Azure CNI Overlay + Cilium, weekday scheduled stop/start) + self-managed HA Argo CD (`argo-cd-10.20.12`, `v3.6.7`, `ClusterIP`-only, `root` app-of-apps) in `spudossity/gitops`, pulling from `crspudossity` via kubelet `AcrPull` ([ADR 0002](decisions/0002-compute-aks-argocd.md))
- **AI Models (Planned):** Microsoft Foundry

## Infrastructure Topology (`spudossity/infra`)

`spudossity/infra` separates reusable OpenTofu modules from live Terragrunt stacks:

```text
modules/
├── resource-group/          # azurerm_resource_group (environment: shared|dev|staging|prod)
├── container-registry/      # azurerm_container_registry (Basic default, admin_enabled=false)
├── aks/                     # azurerm_kubernetes_cluster + outbound PIP + UAI + kubelet AcrPull
├── key-vault/               # azurerm_key_vault (RBAC authorization) + Secrets Officer/User role assignments
└── workload-identity/       # azurerm_user_assigned_identity + federated credential (AKS SA subject) + role assignments

live/
├── _envcommon/
│   ├── resource-group.hcl       # multi-environment unit definition
│   ├── aks.hcl                  # multi-environment AKS unit (depends on ../resource-group & ../../shared/container-registry)
│   ├── key-vault.hcl            # kv-spudossity-<env>
│   ├── eso-platform-identity.hcl # id-eso-platform-<env> -> Key Vault Secrets User on shared vault
│   ├── eso-env-identity.hcl     # id-eso-<env> -> Key Vault Secrets User on env vault
│   └── renovate-identity.hcl    # id-renovate-<env> -> AcrPull on crspudossity
├── shared/                  # cross-environment singletons (spudossity/infra#10, PR #11)
│   ├── env.hcl
│   ├── resource-group/      # rg-infra-shared (live)
│   ├── container-registry/  # crspudossity / crspudossity.azurecr.io (live, Basic SKU)
│   └── key-vault/           # kv-spudossity-shared (live, RBAC, platform secrets)
└── dev/                     # per-environment stack
    ├── env.hcl
    ├── resource-group/      # rg-infra-dev (live)
    ├── aks/                 # aks-infra-dev (live, 3 × Standard_D2s_v5)
    ├── key-vault/           # kv-spudossity-dev (live, 7-day soft delete, purge protection off)
    ├── eso-platform-identity/ # id-eso-platform-dev
    ├── eso-env-identity/    # id-eso-dev
    └── renovate-identity/   # id-renovate-dev
```

- **Boundary rule:** `live/_envcommon/` holds units instantiated across multiple environments (`resource-group`, `aks`, `key-vault`, the `*-identity` units, future networking). `live/shared/` holds cross-environment singletons (`container-registry`, `kv-spudossity-shared`, future DNS zones).
- **Cross-env consumption:** Per-environment stacks reference shared outputs via Terragrunt `dependency` blocks pointing to `../../shared/<unit>` (for example, `live/_envcommon/aks.hcl` wires `aks-infra-dev` kubelet `AcrPull` to `../../shared/container-registry`).
- **Current Azure state (`eastus2`):**
  - `rg-infra-shared` and `crspudossity` (`crspudossity.azurecr.io`, Basic SKU) are live (`Deploy shared` run `50867401262`). The legacy per-env `crspudossitydev` registry was destroyed via OpenTofu (`Deploy dev` run `50852869016`).
  - `rg-infra-dev` and `aks-infra-dev` are live (`spudossity/infra` PRs `#27`, `#28`, `#30`, `#32`; live apply run `50890376858`):
    - **Control plane:** AKS Free tier, OIDC issuer + Workload Identity enabled, Kubernetes RBAC with Entra ID + Azure RBAC authorization, local accounts disabled (`spudossity/infra` PR `#40`).
    - **Node pool (`system`):** `3 × Standard_D2s_v5`, `max_pods = 110`, `64 GiB` Managed OS disk, in-place rotation via `temporary_name_for_rotation = "systemtmp"`.
    - **Networking:** Azure CNI Overlay with Cilium data plane and network policy, Standard Load Balancer, static outbound Public IP `pip-aks-infra-dev-outbound` (`172.206.26.122`, zone `1`).
    - **Identity & ACR:** User-assigned cluster identity `id-aks-infra-dev` (`Network Contributor` on the outbound PIP) and kubelet identity granted `AcrPull` on `crspudossity`.
    - **Power schedule:** `.github/workflows/aks-schedule.yml` runs idempotent `az aks start` at `13:17 UTC` (08:17 EST / 09:17 EDT) and `az aks stop` at `23:23 UTC` (18:23 EST / 19:23 EDT) Monday–Friday, plus manual `workflow_dispatch` (`start`, `stop`, `status`).

- **Secrets & workload identities (`spudossity/infra` PRs `#43`, `#45`, `#48`):**
  - `modules/key-vault` creates RBAC-authorized vaults (`standard` SKU, public network access, module defaults 90-day soft delete + purge protection). `kv-spudossity-shared` keeps module defaults; `kv-spudossity-dev` overrides to 7-day soft delete and purge protection off. One admin principal holds `Key Vault Secrets Officer` on both.
  - `modules/workload-identity` creates a user-assigned identity, a federated credential for `system:serviceaccount:<namespace>:<name>` on the AKS OIDC issuer, and role assignments:

| Identity | Unit | Federated ServiceAccount | Role |
| --- | --- | --- | --- |
| `id-eso-platform-dev` | `live/dev/eso-platform-identity` | `external-secrets/eso-platform` | `Key Vault Secrets User` on `kv-spudossity-shared` |
| `id-eso-dev` | `live/dev/eso-env-identity` | `external-secrets/eso-dev` | `Key Vault Secrets User` on `kv-spudossity-dev` |
| `id-renovate-dev` | `live/dev/renovate-identity` | `renovate/renovate` | `AcrPull` on `crspudossity` |

## GitOps & Argo CD (`spudossity/gitops`)

`spudossity/gitops` owns cluster bootstrap, platform add-ons, policy guardrails, observability, and declarative workload delivery (`spudossity/gitops` `main` @ `df398138`):

```text
.github/workflows/
├── bootstrap-argocd.yml     # workflow_dispatch OIDC + kubelogin Helm bootstrap & root-app apply (supports dry_run)
├── ci.yml                   # Helm/Kustomize render, Application/AppProject validation, ACR mirror check, Gatekeeper + gator
└── mirror-images.yml        # az acr import from mirror/images.yaml into crspudossity.azurecr.io (dispatch, push to main, same-repo PRs)
bootstrap/argocd/
└── values.yaml              # Shared Helm values for bootstrap and self-managed argocd Application
clusters/aks-eastus2-01/     # Region-numbered AKS cluster key (platform add-ons decoupled from workload envs)
├── root-app.yaml            # Root app-of-apps syncing */apps/*.yaml recursively
├── platform/
│   ├── projects/            # AppProjects (platform, agents, domain-namespaces, default)
│   └── apps/                # Env-free platform Applications (argocd, argocd-network-policy, projects, gatekeeper*, cert-manager, external-secrets*, otel-*, temporal, renovate)
└── dev/
    ├── namespaces/          # Workload namespaces <app>-dev (agent-registry, cluster-meta, dependency-steward, mcp-gateway, orchestrator, specialist), kustomization.yaml, and one *-dev-quota.yaml (ResourceQuota + LimitRange) per namespace
    └── apps/                # dev-namespaces Application (project domain-namespaces) + dev-workloads ApplicationSet (project agents)
apps/<addon>/                # Platform add-ons: base/ + cluster-scoped overlays/aks-eastus2-01/ (incl. agent-platform-rbac, external-secrets, temporal, renovate)
workloads/<app>/             # App workloads: base/ + cluster+env-scoped overlays/aks-eastus2-01/<env>/ (agent-registry, cluster-meta, dependency-steward, mcp-gateway, orchestrator, specialist; each has a domain.json)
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
  - OPA Gatekeeper `v3.24.0` (`failurePolicy: Ignore` + system namespace exemptions for `az aks stop`/`start` safety) with 11 constraints: `K8sAllowedRepos` (`crspudossity.azurecr.io/`), `K8sBlockLoadBalancer`, and `K8sBlockPersistentDisks` in `deny`; 8 constraints (`psp-*`, `disallowed-tags`, `container-resources`) in `warn`.
  - **Stateless cluster invariant (`spudossity/gitops#93`):** `K8sBlockPersistentDisks` denies `PersistentVolumeClaim`s, `StatefulSet`s with `volumeClaimTemplates`, and Pod volumes backed by `persistentVolumeClaim`, `ephemeral`, `azureDisk`, `azureFile`, or `csi` (except `kube-system`, `kube-public`, `kube-node-lease`). `emptyDir`, `configMap`, `secret`, `downwardAPI`, `projected`, and `hostPath` stay allowed. Ephemeral in-cluster telemetry loss is accepted.
  - All 14 platform images are mirrored to `crspudossity.azurecr.io/mirror/...` via `mirror/images.yaml` and verified in PR CI alongside `gator` `v3.24.0`. `mirror-images.yml` imports missing images on `workflow_dispatch`, on pushes to `main` touching `mirror/images.yaml`, and on `pull_request` changes to `mirror/images.yaml` from the same repo (fork PRs are skipped), so Renovate image bumps are mirrored before merge (`spudossity/gitops#112`).
- **Secrets sync — External Secrets Operator (`spudossity/gitops#86`):**
  - `external-secrets` `v3.0.0` (wave `1`, `external-secrets` namespace, webhook `failurePolicy: Ignore`) plus `external-secrets-stores` (wave `2`) with two Workload Identity `ClusterSecretStore`s:
    - `azure-kv-platform` → `https://kv-spudossity-shared.vault.azure.net/` via `external-secrets/eso-platform`; usable from `argocd`, `cert-manager`, `gatekeeper-system`, `observability`, `opentelemetry-operator-system`, `renovate`.
    - `azure-kv-dev` → `https://kv-spudossity-dev.vault.azure.net/` via `external-secrets/eso-dev`; usable from namespaces matching `.*-dev$`.
  - Current `ExternalSecret`s: `renovate/renovate-github-app` (Renovate GitHub App credentials) from `azure-kv-platform`.
- **Temporal dev server (`spudossity/gitops#96`, `#106`, wave `3`):** Single-replica `temporalio/temporal:1.11.0` `server start-dev` `Deployment` (`Recreate`) in `temporal`, `ClusterIP` on `7233` (gRPC), `8233` (Web UI), `9090` (metrics). The dev server registers the `Keyword` Search Attributes `AgentName`, `UserId`, `SessionId`, `ParentTaskId`, and `SkillId` declaratively through repeated `--search-attribute=<Name>=Keyword` args (`spudossity/gitops#134`, PR `#135`), so they are re-registered on every pod restart of the in-memory server. No volumes; state does not survive a restart. Ingress `NetworkPolicy` allows gRPC from namespaces labeled `spudossity.io/domain: agents` and same-namespace pods, and metrics from `otel-collector-cluster-collector` in `observability`. `scripts/dev-access.sh` port-forwards Argo CD (`8080`) and Temporal UI (`8233`); `workloads/_template` carries a commented opt-in `TEMPORAL_ADDRESS=temporal.temporal.svc.cluster.local:7233`.
- **Self-hosted Renovate (`spudossity/gitops#112`, wave `3`):** Stateless `CronJob` `renovate` in namespace `renovate`, schedule `0 */6 * * *`, `concurrencyPolicy: Forbid`, 30-minute deadline, `renovate:45.48.4`, all state in `emptyDir`, default-deny ingress. Pod uses ServiceAccount `renovate` with Workload Identity (`id-renovate-dev`). `run.mjs` mints a GitHub App installation token (credentials from `ExternalSecret` `renovate-github-app`) and an ACR token via the federated identity, passes both in memory, then runs Renovate. `config.js`: autodiscover `spudossity/*`, inherit `spudossity/.github` `default.json` (`inheritConfigStrict`), no onboarding PRs.
  - Org preset `spudossity/.github/default.json` (`.github#16`, `#19`, `#20`): `config:recommended`, GitHub Actions digest pinning, `minimumReleaseAge: 3 days`, dependency dashboard, `*.upstream` and `workloads/_template/**` ignored, custom regex manager for `mirror/images.yaml` source/target pairs, weekly grouped non-major GitHub Actions PRs, grouped `spudossity/actions` PRs. First-party images under `crspudossity.azurecr.io/{apps,agents,tools}/` skip the release-age gate, and their bumps in `workloads/*/overlays/*/dev/**` and `clusters/*/dev/**` automerge once required checks pass. `spudossity/gitops/renovate.json` extends the preset and maps ACR mirror paths back to upstream registries.
- **Observability stack (`spudossity/gitops#3`, PRs `#54` & `#62`, sync waves `1`–`4`):**
  - `cert-manager` `v1.22.0` (wave `1`, `cert-manager` namespace) + `opentelemetry-operator` `v0.165.0` (wave `2`, `opentelemetry-operator-system` namespace, both `ServerSideApply=true` with webhook `failurePolicy: Ignore`).
  - 2-tier `otel-collector` (`opentelemetry-collector-contrib:0.167.0` — `otel-collector-agent` DaemonSet + `otel-collector-cluster` Deployment, wave `4`) in the `observability` namespace, which now belongs to `otel-collector`. There is no in-cluster telemetry backend.
  - `otel-collector-cluster` Prometheus receiver scrapes Argo CD, Gatekeeper, `external-secrets-metrics.external-secrets:8080` (60s, `spudossity/gitops#108`), and `temporal.temporal:9090` (30s, `spudossity/gitops#113`).
  - **Export:** `otel-collector-cluster` exports only to Grafana Cloud through `otlphttp/grafana_cloud` in all 4 pipelines: `metrics`, `logs`, `logs/k8s_events`, and `traces`. The agent collector exports only to the cluster collector.
  - **Grafana Cloud dashboards:** managed as code in `infra:modules/grafana-dashboards`. The `Platform` folder holds `Cluster & Pod Health`, `Argo CD Sync & Health`, `External Secrets`, `Temporal`, and `GenAI Agents` (uid `genai-agents`); the `Gatekeeper` folder holds `Gatekeeper Violations`.
  - **Grafana Cloud alerting:** 7 rules in `infra:modules/grafana-alerting`. Rules labeled `notify: lead-engineer` route to contact point `lead-engineer-webhook`:

| Alert | Condition | `for` |
| --- | --- | --- |
| `GatekeeperViolation` | Loki audit `violation_audited` events | `10m` |
| `GatekeeperDenyViolations` | `gatekeeper_violations{enforcement_action="deny"} > 0` | `10m` |
| `ExternalSecretNotReady` | `externalsecret_status_condition{condition="Ready",status="False"}` | `10m` |
| `ArgoCDAppUnhealthy` | `argocd_app_info{health_status!="Healthy"}` | `15m` |
| `ArgoCDAppOutOfSync` | `argocd_app_info{sync_status!="Synced"}` | `15m` |
| `StewardScheduleOverdue` | see [dependency-steward](../operations/dependency-steward.md) | `10m` |
| `RenovateJobFailed` | Loki k8s Warning event, reason `BackoffLimitExceeded` or `DeadlineExceeded`, on a Job in the `renovate` namespace within 15m | `0s` |
- **Workloads (`dev-workloads` `ApplicationSet`, sync wave `5`):**
  - All 6 workloads (`agent-registry`, `cluster-meta`, `dependency-steward`, `mcp-gateway`, `orchestrator`, `specialist`) are in domain `agents` via `workloads/<app>/domain.json`. The ApplicationSet sets `spec.project: agents` and `spudossity.io/domain: agents` (see [Domain Boundaries](#domain-boundaries)). It lists the overlay paths `workloads/<app>/overlays/aks-eastus2-01/dev` explicitly, one `path:` per app, and keeps the Go `path.Match`-compatible `_template` exclusion `workloads/_*/overlays/*/*` (`spudossity/gitops#61`, PR `#64`), generating `dev-<app>` `Application`s targeting namespace `<app>-dev`.
  - **Agent platform Phase 2 on dev (`spudossity/gitops` PR `#136`):**
    - `agent-registry` in `agent-registry-dev` (`workloads/agent-registry/`), ServiceAccount `agent-registry` with automounted token. Env: `AGENT_LABEL_SELECTOR=spudossity.io/component=agent`, `REGISTRY_POLL_INTERVAL_SECONDS=30`, `REGISTRY_STALE_TTL_SECONDS=180`. The `orchestrator` and `specialist` Services carry `spudossity.io/component: agent`.
    - `apps/agent-platform-rbac/` (platform `Application` `agent-platform-rbac`, wave `4`): `ClusterRole` `agent-registry-services-reader` (`services` `get`/`list`/`watch`) bound to `agent-registry-dev/agent-registry`; `ClusterRole` `mcp-gateway-tokenreviewer` (`tokenreviews` `create`) bound to `mcp-gateway-dev/mcp-gateway`.
    - `mcp-gateway`: ConfigMap `mcp-gateway-tool-policy` generated from `workloads/mcp-gateway/base/tool-policy.json` and mounted read-only at `/etc/mcp-gateway` (`TOOL_POLICY_PATH=/etc/mcp-gateway/tool-policy.json`, `MCP_GATEWAY_TOKEN_AUDIENCE=mcp-gateway`). The policy allows `system:serviceaccount:specialist-dev:specialist` to call `mcp-gateway/http_get`.
    - `specialist`: `automountServiceAccountToken: false`, plus a projected ServiceAccount token (`audience: mcp-gateway`, `expirationSeconds: 3600`) at `/var/run/secrets/spudossity/mcp-token/token`, read through `MCP_TOKEN_PATH`.
    - **Kubernetes API egress:** `agent-registry` and `mcp-gateway` `NetworkPolicy` objects select both `Ingress` and `Egress`, so unlisted egress is denied. Each adds a namespaced `CiliumNetworkPolicy` (`agent-registry-kube-apiserver`, `mcp-gateway-kube-apiserver`) allowing egress `toEntities: [kube-apiserver]` on TCP `443`.
    - All six dev overlays (`agent-registry`, `cluster-meta`, `dependency-steward`, `mcp-gateway`, `orchestrator`, `specialist`) pin a SemVer tag (`:X.Y.Z`), never `:sha-<commit>` or `:latest`.

## Domain Boundaries

A domain is a named boundary for a group of workloads. Rationale, rejected options and migration order: [domain-boundaries design](designs/domain-boundaries.md). This section is the short operating view of what `spudossity/gitops` enforces.

### Domain model

- **Label:** every workload namespace `<app>-<env>` carries `spudossity.io/domain: <domain>`. The Namespace is the source of truth because NetworkPolicy `namespaceSelector` reads namespace labels. All 6 dev namespaces carry `agents`; the `workloads` value and the `apps` AppProject are retired.
- **Declaration:** each `workloads/<app>/domain.json` (`{"domain": "agents"}`) names the app's domain. Domain and env are independent: one namespace per app per env, same label across envs.
- **AppProjects:** `platform` (add-ons), `agents` (the 6 agent workloads), `domain-namespaces` (namespace and quota ownership, below) and `default`. A domain's project is named after the domain, and one ApplicationSet per domain lists its overlay paths explicitly.
- **Domain project rules**, enforced in CI by `scripts/validate-applications.py`:
  - `sourceRepos` is the gitops repo only. Destinations are the in-cluster server with explicit namespaces: no globs, no platform namespaces.
  - `clusterResourceWhitelist` is pinned per project in `DOMAIN_CLUSTER_RESOURCES`: `agents` has none, `domain-namespaces` has only `Namespace`. An AppProject missing from that map fails CI.
  - `agents` blacklists `ResourceQuota` and `LimitRange` (workloads cannot edit their own quota) and Gateway API kinds except `HTTPRoute`.
  - The ApplicationSet project and the namespace label must equal `domain.json`, and each namespace must be a destination of its own domain project only.
- **Quota ownership:** `domain-namespaces` is a small admin project that owns `Namespace`, `ResourceQuota` and `LimitRange` for workload namespaces. `Application/dev-namespaces` renders `clusters/aks-eastus2-01/dev/namespaces/` with kustomize. Argo CD rejects an empty destination namespace, so the Application sets an anchor `destination.namespace: agent-registry-dev`, and the validator checks every rendered resource's `metadata.namespace` against the project's destinations (design [addendum](designs/domain-boundaries.md#addendum-2027-01-01)).

### Onboarding a new domain

1. Add an AppProject under `clusters/aks-eastus2-01/platform/projects/`, modeled on `agents.yaml`, with explicit destinations and the `ResourceQuota`/`LimitRange` blacklist.
2. Add the project to `DOMAIN_CLUSTER_RESOURCES` in `scripts/validate-applications.py`.
3. Add the domain's namespaces to `clusters/aks-eastus2-01/dev/namespaces/` with the domain label, plus one `*-quota.yaml` per namespace, all listed in that directory's `kustomization.yaml`. Add each namespace to the `domain-namespaces` destinations and to the new project's destinations.
4. Add `workloads/<app>/domain.json` for each workload, and one ApplicationSet for the domain with `spec.project` and `spudossity.io/domain` set to it.
5. Add the new domain's peers to any shared-service NetworkPolicy, such as Temporal. Temporal port 7233 allows only the `agents` domain and its own namespace, so nothing else reaches it by default.

### NetworkPolicy baseline and guard

- **Baseline:** `workloads/_template/base/networkpolicy.yaml` is `default-deny` (`podSelector: {}`, Ingress and Egress) with no ingress and only two egress allows: DNS in `kube-system` (UDP/TCP 53) and the cluster OTel collector in `observability` (TCP 4317). Temporal, MCP, A2A and internet egress go in each workload's own NetworkPolicy, naming each peer. The v1 internet rule (TCP 443 to `0.0.0.0/0` except RFC1918 and link-local ranges) is opt-in per workload; `orchestrator`, `specialist` and `mcp-gateway` use it. Cross-domain traffic is denied because no allowed peer is in another domain; do not add a domain-wide allow.
- **Guard:** `scripts/check-gator.py` renders every workload overlay in CI and fails when:
  - a pod lacks a matching `NetworkPolicy` for both Ingress and Egress (a `CiliumNetworkPolicy` never counts as coverage);
  - a rule has no peers, an empty rule or an empty `namespaceSelector: {}`, a `matchExpressions` namespace selector, unrestricted `0.0.0.0/0` egress, or any ingress `0.0.0.0/0`;
  - a `CiliumClusterwideNetworkPolicy` exists, or a `CiliumNetworkPolicy` is anything but kube-apiserver egress on TCP 443 (an empty `specs` fails).
- **Private endpoints:** the v1 internet rule excludes RFC1918, so a workload using one adds an explicit `ipBlock` for that subnet CIDR in its own policy.

### Quota and LimitRange defaults

Each workload namespace needs exactly one `ResourceQuota` and one `LimitRange`, with no duplicates and no `requests.storage`. Defaults for `agents`, sized for one rolling-update surge pod:

| Object | Values |
| --- | --- |
| `ResourceQuota` | `requests.cpu: 250m`, `requests.memory: 512Mi`, `limits.cpu: 1`, `limits.memory: 1Gi`, `pods: 4` |
| `LimitRange` (container) | default request `50m`/`64Mi`, default limit `250m`/`256Mi` |

To override, edit that namespace's own `*-quota.yaml`; there is no shared patch layer. An undersized quota shows as Pending pods with `FailedCreate` events.

### Stateful domains

The cluster stays stateless. A domain that needs durable state uses an external managed database, and `block-persistent-disks` gets no exception: [ADR 0003](decisions/0003-stateful-domains.md) (Proposed).

## Games (`spudossity/games`)

Design: [games](designs/games.md) (Draft). Rollout follows its sub-issue split, so check the design and gitops for what has merged. Ingress context: [ingress design](designs/ingress.md#addendum-2027-01-01-games-route-exception).

- **What:** a mobile-first games hub at `/games/` with Sudoku first, launching each game at `/games/<game>/`. It installs as one PWA on iPhone and Chrome for macOS, and plays offline after one online visit, because the dev cluster is stopped nights and weekends. There are no accounts or backend; saved progress is in localStorage.
- **Delivery:** one public monorepo `spudossity/games` (TypeScript + Vite, plain DOM). One image `crspudossity.azurecr.io/apps/games:<X.Y.Z>` holds the hub and every game, released by one release-please release. Renovate bumps the tag in gitops.
- **`games` domain:** a second domain beside `agents`. One workload `games`, one namespace `games-dev` labeled `spudossity.io/domain: games`, AppProject `games` and ApplicationSet `dev-games`. It reuses the [onboarding steps](#onboarding-a-new-domain) and the agents quota defaults. Details: [domain-boundaries addendum](designs/domain-boundaries.md#addendum-2027-01-01-games-domain).
- **Workload:** one non-root nginx pod (1 replica, port 8080, read-only root FS), `default-deny` NetworkPolicy with no egress and one ingress peer from the gateway, no PVC.
- **Route:** one HTTPRoute `PathPrefix /games/` on the shared hostname, admitted by adding `games` to the `https` listener selector. Unlike other apps it has **no** `URLRewrite`, so the browser URL, PWA scope and service worker scope match. `scripts/check-gator.py` carries a narrow exception for it. It does not claim `/`.
- **TLS:** the shared public certificate moves to Let's Encrypt production before the route merges, and stays there if games is removed.
- **Removal:** one game is one folder plus one catalog line. The whole feature has a listed footprint; the namespace and AppProject need a manual delete because pruning is disabled for them ([design](designs/games.md#removal)).

## Agent Framework (`spudossity/agent-framework`)

- `main` @ `bc5163db` is the `.NET 10` multi-agent framework (`AgentFramework.slnx`, target `net10.0`): shared `src/AgentSdk` plus the services `src/Orchestrator`, `src/Specialist`, `src/ClusterMeta`, `src/McpGateway`, `src/AgentRegistry`, and `src/DependencySteward`. `src/AgentSdk` holds Temporal `AgentRunWorkflow`, the A2A server/client, the MCP Streamable HTTP client, the Microsoft Foundry model client, and OTel wiring.
- **A2A:** `MapAgentA2A` serves `GET /.well-known/agent-card.json`, `POST /a2a` (`tasks/send`, `tasks/get`, `tasks/cancel`), `GET /healthz`, and `GET /readyz`. Tasks run `AgentRunWorkflow` on task queue `agent.<name>` with `RejectDuplicate`, so a repeated `task_id` never starts a second run.
- **Temporal WorkflowId (`spudossity/agent-framework#29`, PR `#31`):** `agent:{agentName}:{taskId}`, built by `TemporalTaskBackend.WorkflowIdFor(agentName, taskId)` and used by `tasks/send`, `tasks/get`, `tasks/cancel`, and approval signals. `user_id` is not part of the ID.
- **Search Attributes (PR `#31`):** each run attaches the `Keyword` attributes `AgentName` (always) and `UserId`, `SessionId`, `ParentTaskId`, `SkillId` (omitted when null or blank), enabling visibility queries such as `UserId = "..."` or `ParentTaskId = "..."`. They must be registered on the Temporal namespace first; the dev server registers them from its manifest (see Temporal dev server above).
- **Human approval gate (Phase 2, `spudossity/agent-framework#28`, PR `#30`):** when a tool or delegation raises `ToolApprovalRequiredException`, `AgentRunWorkflow` sets `WaitingApproval` with a `PendingApproval` and waits for the `ApproveToolCall` or `RejectToolCall` signal, keyed by `callId`. The wait lasts up to `TaskBudget.ApprovalTimeoutMs` (default 15 minutes, clamped to the remaining `DeadlineMs`). Timeout fails closed with `approval_timeout`; rejection fails closed with `approval_rejected`. The `[WorkflowQuery("GetState")]` query exposes the state, and `tasks/get` returns `WaitingApproval` with `PendingApproval` while the run waits.
- **`agent-registry` (Phase 2, PR `#30`):** stateless in-memory registry. It lists and watches Services labeled `spudossity.io/component=agent` through the Kubernetes API and fetches each `/.well-known/agent-card.json`. Endpoints: `/healthz`, `/readyz` (503 until the initial sync), `/agents` (`?skill=`, `?tag=`, `?include_unhealthy=`), `/agents/{name}`.
- **`mcp-gateway` security (Phase 2, PR `#30`):** `/mcp` requires `Authorization: Bearer <projected ServiceAccount token>`. `TokenReviewAuthMiddleware` validates it with a Kubernetes `TokenReview` for audience `MCP_GATEWAY_TOKEN_AUDIENCE` (default `mcp-gateway`), caches positive results for 60s, and fails closed with `401`. `ToolPolicyMiddleware` then checks each `tools/call` against the `ToolPolicy` file (`TOOL_POLICY_PATH`), keyed by the caller subject `system:serviceaccount:<namespace>:<name>`, and returns `403` on deny. `/healthz` and `/readyz` stay open. `specialist` sends its projected token through `ProjectedTokenHandler`, which re-reads the token file per request.
- **Images (`spudossity/agent-framework#47`):** `.github/workflows/build-push.yml` builds `crspudossity.azurecr.io/agents/{orchestrator,specialist,agent-registry,dependency-steward}` and `crspudossity.azurecr.io/tools/{cluster-meta,mcp-gateway}` on pull requests, pushes to `main`, `workflow_dispatch`, and `workflow_call`. It pushes to ACR only when `.github/workflows/release.yml` calls it with the release tag after release-please creates a release, and pushes only the SemVer tag `:X.Y.Z` (leading `v` stripped). Other runs build the images and push nothing.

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

### Semantic Versioning Policy (`spudossity/.github#26`)

- **Repositories:** every `spudossity` repository releases with `vMAJOR.MINOR.PATCH` tags and GitHub Releases from release-please. A caller workflow in each repo invokes the reusable `spudossity/actions/.github/workflows/release.yml`, pinned to a full commit SHA. Merging the rolling Release PR creates the tag and release; nothing auto-merges.
- **Container images:** first-party ACR images (`crspudossity.azurecr.io/{apps,agents,tools}/`) are tagged with SemVer so Renovate's default `semver` versioning can order them and auto-bump dev overlays (`spudossity/.github` `default.json` automerges those bumps in `workloads/*/overlays/*/dev/**` and `clusters/*/dev/**` once required checks pass). Opaque `:sha-<commit>` tags are not orderable, which is why Renovate did not bump them.
- **Current state (measured on `main`):** `spudossity/actions` and `spudossity/infra` release `v0.3.0` through release-please, and `spudossity/agent-framework` released `v0.5.1`. `spudossity/gitops`, `spudossity/docs`, and `spudossity/.github` have a release-please caller workflow but no SemVer tag yet. `agent-framework` pushes images to ACR only on release, tagged `:X.Y.Z` (`spudossity/agent-framework#47`), and the six gitops base deployments and dev overlays pin SemVer `:X.Y.Z` tags. For first-party images, Renovate updates only the dev overlays, and those bumps automerge once required checks pass.
