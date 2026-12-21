# ADR 0002: Dev Compute on AKS (Free Tier + Scheduled Stop/Start) with Argo CD

- **Status:** Accepted ([`spudossity/infra#14`](https://github.com/spudossity/infra/issues/14))
- **Date:** 2026-12-21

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

## Consequences

- **Positive:** Preserves full Kubernetes + Argo CD GitOps parity with the team's existing practices and supports Kubernetes-native workloads (CRDs, operators, Helm/Kustomize) without a later platform migration.
- **Tradeoff:** Consumes `~$42–$55/mo` incremental (`~$47–$60/mo` with ACR) under weekday stop/start — including a `$26.70/mo` floor (`E6` disk) when idle — compared to `~$1–$5/mo` on ACA Consumption, leaving `~$90–$103/mo` of the `$150/mo` credit cap for Microsoft Foundry and other services.
- **Operational scope:** Requires maintaining the AKS OpenTofu module, scheduled stop/start automation, Argo CD bootstrap/upgrades, ingress, and TLS certificates.
