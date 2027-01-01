# ADR 0002: Dev Compute on AKS (Free Tier + Scheduled Stop/Start) with Argo CD

- **Status:** Accepted & Implemented ([`spudossity/infra#14`](https://github.com/spudossity/infra/issues/14), [`spudossity/.github#10`](https://github.com/spudossity/.github/issues/10); `spudossity/infra` PRs `#27`, `#28`, `#30`, `#32`; `spudossity/gitops` PRs `#2`, `#8`, `#9`, `#11`)
- **Date:** 2026-12-21
- **Amended by:** [ADR 0004](0004-ingress-in-cluster-gateway.md), which replaces the `ClusterIP`-only access in Consequences with one opt-in inbound path on a static public IP. The rest of this ADR is unchanged.

## Context

`spudossity` runs in a personal Azure subscription (`eastus2`) with a `$150/mo` credit cap, dev-only workloads, and no redundancy requirement. Shared container storage is already live via `crspudossity` (`live/shared/container-registry`, Basic ACR, `~$5/mo`). Before standing up compute, we evaluated **Azure Container Apps (Consumption)** against **Azure Kubernetes Service (AKS) + Argo CD** (`spudossity/infra#14`).

### Alternatives Considered (Azure Retail Prices API, `eastus2` / `Global`, 2026-12-21)

- **Azure Container Apps (Consumption, scale-to-zero):**
  - `$0/mo` fixed floor (managed Envoy ingress + TLS, `5 GB/mo` free Log Analytics).
  - `~$0–$15/mo` incremental compute for dev usage (`~$1–$5/mo` typical light dev), leaving `~$135–$144/mo` of the credit cap for Microsoft Foundry and data services.
  - No native Argo CD / Kubernetes control plane; declarative deploys run via OpenTofu/Terragrunt or GitHub Actions.
- **AKS (Free tier, single dev node, scheduled stop/start) + Argo CD:**
  - `$0/mo` control plane (Free tier; Standard SLA is `$73/mo` and stays off).
  - **`$26.70–$39.82/mo` fixed floor even while stopped** (`az aks stop` pauses VM compute only; Standard Load Balancer `$18.25/mo`, Static Public IP `$3.65/mo`, and Managed OS Disk `$4.80/mo` for `E6` up to `$17.92/mo` for default `P10` bill 24/7).
  - **`~$42–$55/mo` incremental** with scheduled stop/start (~180h/mo = 8h/weekday) on an 8 GiB node such as `Standard_B2ms` (`$0.0832/hr` = `$14.98/mo` @ 180h; `$60.74/mo` always-on), plus `~$5/mo` for existing ACR.

## Decision

1. **Use AKS (Free tier) + Argo CD** as the dev compute and GitOps layer in `eastus2`, matching the team's established Kubernetes + Argo CD workflow.
2. **Single-node dev cluster with scheduled stop/start:** Provision one dev node pool (no redundancy) in `live/dev/` via `spudossity/infra`, wired to `crspudossity` (`live/shared/container-registry`) using `AcrPull` on the cluster's kubelet Managed Identity via Terragrunt `dependency "../../shared/container-registry"`.
3. **Apply cost and operational guardrails from day one:**
   - **8 GiB RAM node floor** (e.g., `Standard_B2ms` or `Standard_D2s_v3`): a 4 GiB `Standard_B2s` leaves only `~2.9–3.2 GiB` allocatable after AKS reservations, which is too tight for `kube-system` + non-HA Argo CD + dev workloads.
   - **Tune `max_pods` down** (e.g., `30` instead of Azure CNI Overlay's default `250`) to reclaim kubelet memory reservation (`~5.9 GiB` → `~7.25 GiB` allocatable on an 8 GiB node).
   - **Explicit `E6` (64 GiB Standard SSD, `$4.80/mo`) OS disk** instead of AKS's default `P10` (128 GiB Premium SSD, `$17.92/mo`) to keep the stopped fixed floor near `$26.70/mo` rather than `$39.82/mo`.
   - **Non-HA Argo CD install** with unused optional components (Dex, notifications) disabled for single-user dev.
   - **Scheduled `az aks stop` / `az aks start` hygiene:** leave a 15–30 minute buffer between stop and start operations, expect a catch-up Argo CD sync burst on wake, avoid wildcard validating/mutating admission webhooks that can block cluster stop/drain, and perform application rollbacks via Git revert rather than imperative cluster edits.

## Implementation Addendum (2026-12-21)

Before shipping platform add-ons (Gatekeeper, OpenTelemetry observability, and workload deployments), `aks-infra-dev` and Argo CD were upgraded from the initial single-node non-HA baseline to a 3-node HA layout while keeping the Free-tier control plane, `ClusterIP`-only access, and weekday stop/start schedule:

- **AKS (`spudossity/infra` PRs `#27`, `#28`, `#30`, `#32`; live apply run `50890376858`):**
  - Rotated in place to **`3 × Standard_D2s_v5`** (`6 vCPU / 24 GiB` total), **`max_pods = 110`**, `64 GiB` Managed OS disk, Azure CNI Overlay + Cilium, outbound Static Public IP `172.206.26.122` (zone `1`), kubelet `AcrPull` on `crspudossity`.
  - Weekday stop/start live in `.github/workflows/aks-schedule.yml` (`13:17 UTC` start / `23:23 UTC` stop, Mon–Fri).
- **Argo CD HA (`spudossity/gitops` PRs `#2`, `#8`, `#9`, `#11`; live bootstrap run `50895018206`):**
  - Bootstrapped chart `argo/argo-cd` `10.20.12` (`v3.6.7`) in HA mode: **13 pods** (`server` ×2, `repo-server` ×2, `applicationset` ×2, `controller` ×1, `redis-ha-server` ×3, `redis-ha-haproxy` ×3 with `maxSurge: 0, maxUnavailable: 1`), `ClusterIP`-only, `dex` and `notifications` disabled, self-managed via `root` app-of-apps.

## Consequences

- **Positive:** Preserves full Kubernetes + Argo CD GitOps parity with the team's existing practices, supports Kubernetes-native workloads (CRDs, operators, Helm/Kustomize) without a later platform migration, and gives headroom for HA Argo CD and upcoming platform add-ons across 3 nodes.
- **Tradeoff:** Consumes more monthly Azure credit than the original single-node baseline (3 × `Standard_D2s_v5` VMs during weekday hours plus 3 Managed OS disks), partially offset by the weekday stop/start schedule and `ClusterIP`-only access (no extra ingress LoadBalancer/Public IP).
- **Operational scope:** Requires maintaining the AKS OpenTofu module, scheduled stop/start automation, and self-managed Argo CD upgrades in `spudossity/gitops`.
