# Design: Retire otel-lgtm and move dashboards to Grafana Cloud

- **Status:** Draft
- **Parent Feature issue:** [spudossity/.github#60](https://github.com/spudossity/.github/issues/60)
- **Conformance sign-off:** pending

Design tracked by [docs#47](https://github.com/spudossity/docs/issues/47). Snapshots: gitops `main` `0dc1116`, draft [gitops#207](https://github.com/spudossity/gitops/pull/207) at `6110504`, infra `main`, docs `main` `47a97b5`. Grafana Cloud state read through its HTTP API on Dec 31, 2026.

## Context

Justin chose to remove the in-cluster `otel-lgtm` stack now and move the 6 custom dashboards to Grafana Cloud in parallel (Dec 31). The Cloud cutover for metrics, logs, traces and all 7 alerts is verified ([gitops#158](https://github.com/spudossity/gitops/issues/158), [gitops#195](https://github.com/spudossity/gitops/issues/195), [infra#85](https://github.com/spudossity/infra/pull/85)).

**Measured, repo:**
- `apps/otel-backend` runs one `grafana/otel-lgtm:0.44.0` Deployment (requests 250m CPU / 1Gi, `emptyDir` storage) plus its Service, NetworkPolicy, the `lead-engineer-webhook` ExternalSecret, 6 dashboards, 5 alert-rule files holding 7 rules, a contact point and a notification policy (`apps/otel-backend/base/kustomization.yaml:4-34`).
- The `otel-backend` Application has no `resources-finalizer.argocd.argoproj.io` (`clusters/aks-eastus2-01/platform/apps/otel-backend.yaml:3-7`). `root` has that finalizer and `prune: true` (`clusters/aks-eastus2-01/root-app.yaml:8-9,24`).
- `apps/otel-backend/base/namespace.yaml:1-6` is the only manifest that declares the `observability` Namespace, annotated `Prune=false`. `otel-collector` also runs in `observability`, and its Application sets `CreateNamespace=true` (`clusters/aks-eastus2-01/platform/apps/otel-collector.yaml:23`).
- `otel-collector-cluster` dual-exports all 4 pipelines to `otlphttp` (otel-lgtm) and `otlphttp/grafana_cloud` (`apps/otel-collector/base/otel-collector-cluster.yaml:112-138`). The agent collector exports only to the cluster collector (`otel-collector-agent.yaml:90-105`).
- All 6 workloads send OTLP to `otel-collector-cluster-collector.observability.svc.cluster.local:4317`, never to otel-lgtm directly.

**Measured, Grafana Cloud API:**
- Datasources: `grafanacloud-prom` (prometheus, default), `grafanacloud-logs` (loki), `grafanacloud-traces` (tempo).
- Folders `Platform` (`cg87d7ersm2v4a`) and `Gatekeeper` (`ag87d7e0gq2o0a`) already exist, created by `modules/grafana-alerting`.
- Dashboards: only Grafana Cloud built-ins. None of the 6 custom UIDs exists.
- Alerts: all 7 rules are present and unpaused, with `noDataState: OK` and `execErrState: Error`. Contact point `lead-engineer-webhook` and the `notify = lead-engineer` route exist. No mute timings.

## Goals and non-goals

Goals:
- Grafana Cloud holds the 6 dashboards as code in infra, with the same UIDs, folders and queries.
- otel-lgtm and its Argo CD Application are removed through GitOps only, without orphaning workloads and without deleting the `observability` namespace or otel-collector.
- No telemetry, alert, contact point or route is lost.
- Docs describe Grafana Cloud only.

Non-goals:
- The empty `k8s_pod_phase_ratio` and `k8s_container_ready_ratio` panels in `cluster-pod-health` (Running, Pending and Failed pods, Running pods by namespace, Unready containers). Known separate gap; port them as-is.
- Changing alert rules, collector scrape targets, or node pool size ([infra#35](https://github.com/spudossity/infra/issues/35)).
- Building [agent-framework#43](https://github.com/spudossity/agent-framework/issues/43).

## Components and data flow

```mermaid
flowchart LR
    W[Workloads and agents] --> C[otel-collector-cluster in observability]
    C -- today: dual export --> L[otel-lgtm: Grafana, Prometheus, Loki, Tempo]
    C -- today and after --> G[Grafana Cloud]
    I[infra modules/grafana-dashboards] -- grafana_dashboard --> G
    A[infra modules/grafana-alerting] -- owns Platform and Gatekeeper folders, 7 rules --> G
```

After removal, the collector exports only to Grafana Cloud, and Grafana Cloud serves dashboards and alerts.

## Module boundaries

| Repo | Path | Owns | Change |
| --- | --- | --- | --- |
| infra | `modules/grafana-dashboards/` (new) | Copies of the 6 dashboard JSONs, datasource remap, `grafana_dashboard` resources | Add |
| infra | `modules/grafana-alerting/` | `Platform` and `Gatekeeper` folders, 7 rules, contact point, notification policy | Call `grafana-dashboards`, passing folder UIDs |
| infra | `live/_envcommon/grafana-cloud.hcl`, `live/dev/grafana-cloud/` | Grafana provider and Terragrunt wiring | One-line change to `live/_envcommon/grafana-cloud.hcl:18` in the sub-issue 1 PR; `live/dev/grafana-cloud/` unchanged |
| gitops | `clusters/aks-eastus2-01/platform/apps/otel-backend.yaml` | otel-backend Application | Prepare PR adds the finalizer; removal PR deletes the file |
| gitops | `apps/otel-backend/base/namespace.yaml` | `observability` Namespace | Prepare PR adds `Delete=false` |
| gitops | `apps/otel-collector/base/` | Collector, and after removal the Namespace | Removal PR moves `namespace.yaml` here |
| gitops | `apps/otel-backend/` | otel-lgtm stack | Removal PR deletes it |
| docs | `architecture/overview.md`, `operations/dependency-steward.md`, `architecture/designs/dependency-steward-temporal-schedule.md` | System docs | Cleanup sub-issue |

Why a child module instead of a second Terragrunt unit: `modules/grafana-alerting` already owns the two folders (`main.tf:21-24,145-148`). A separate unit would need its own state and a folder lookup by title, or it would create duplicate folders. Calling the child module from `grafana-alerting` keeps one state and one owner per folder.

## Contracts (types and APIs)

### Dashboard sources

Copy the 6 files byte-for-byte from gitops `apps/otel-backend/base/grafana/dashboards/` at `0dc1116` into `modules/grafana-dashboards/dashboards/`. Infra cannot read gitops at plan time, so a copy is the only option. After removal, gitops history at `0dc1116` stays the reference.

| File | Dashboard UID | Folder (in-cluster provider) | `prometheus` | `loki` | `tempo` |
| --- | --- | --- | --- | --- | --- |
| `argocd-sync-health.json` | `argocd-sync-health` | Platform | 8 | 0 | 0 |
| `cluster-pod-health.json` | `cluster-pod-health` | Platform | 12 | 1 | 0 |
| `external-secrets.json` | `external-secrets` | Platform | 5 | 0 | 0 |
| `gatekeeper-violations.json` | `gatekeeper-violations` | Gatekeeper (`dashboards-provider.yaml:5`) | 3 | 2 | 0 |
| `genai-agents.json` | `genai-agents` | Platform | 6 | 0 | 8 |
| `temporal.json` | `temporal` | Platform | 10 | 0 | 0 |

**Measured:** 55 datasource references. Every one is a panel-level `panels[].datasource` object `{type, uid}`. There are no template variables, annotation datasources, target-level datasources, row or nested panels, library panels, or links. The only Grafana variable is `$__range` in `gatekeeper-violations.json`, and no file contains `${`, so `templatefile()` would also be safe. `temporal.json` also has the dashboard's own `"uid": "temporal"`, so a plain string replace of `tempo` would be wrong; match the full quoted UID or walk the JSON.

### Module `grafana-dashboards`

```hcl
variable "folder_uids" {
  type = object({ platform = string, gatekeeper = string })
}

locals {
  dashboards = {
    "argocd-sync-health"    = "platform"
    "cluster-pod-health"    = "platform"
    "external-secrets"      = "platform"
    "gatekeeper-violations" = "gatekeeper"
    "genai-agents"          = "platform"
    "temporal"              = "platform"
  }
  datasource_uids = {
    prometheus = "grafanacloud-prom"
    loki       = "grafanacloud-logs"
    tempo      = "grafanacloud-traces"
  }
  source = { for uid, _ in local.dashboards : uid => jsondecode(file("${path.module}/dashboards/${uid}.json")) }
  remapped = { for uid, d in local.source : uid => merge(d, {
    panels = [for p in d.panels : merge(p, {
      datasource = merge(p.datasource, { uid = local.datasource_uids[p.datasource.uid] })
    })]
  }) }
}

resource "grafana_dashboard" "this" {
  for_each    = local.dashboards
  folder      = var.folder_uids[each.value]
  config_json = jsonencode(local.remapped[each.key])
  overwrite   = false
}

output "dashboard_uids" {
  value = [for d in grafana_dashboard.this : d.uid]
}
```

In `modules/grafana-alerting/main.tf`:

```hcl
module "dashboards" {
  source      = "../grafana-dashboards"
  folder_uids = { for k, f in grafana_folder.this : k => f.uid }
}
```

In `live/_envcommon/grafana-cloud.hcl:18`, in the same infra PR (sub-issue 1), change the current `source = "${get_repo_root()}/modules/grafana-alerting"` to:

```hcl
source = "${get_repo_root()}/modules//grafana-alerting"
```

**Measured by Code Reviewer (Terragrunt 1.2.4):** without `//`, Terragrunt copies only `modules/grafana-alerting`, and `terragrunt init` fails because `../grafana-dashboards` is missing. With `//`, it copies the whole `modules/` tree, so the sibling module resolves and both modules stay flat. **Measured (infra `f2ea9b6`):** `live/dev/grafana-cloud/terragrunt.hcl:6` is the only live unit that includes this file.

Rules:
- **Remap:** replace only `panels[].datasource.uid` through the map above. `type` and every query stay as they are. An unknown UID fails the plan at the map lookup.
- **Dashboard UIDs:** keep the explicit UID in each JSON. Do not set the resource `uid` argument.
- **Folders:** reuse the existing `Platform` and `Gatekeeper` folders. Create no folders.
- **Collisions:** `overwrite = false`. If a dashboard with the same UID already exists outside this state, the apply fails instead of replacing it. None exists today (measured).
- **Provider:** `grafana/grafana` `~> 4.0`, inherited from the parent module (`modules/grafana-alerting/versions.tf:9-12`).

## Removal sequence in gitops

### Why two PRs

`root` prunes the `otel-backend` Application when its file is deleted. Without the resources finalizer, Argo CD deletes only the Application and leaves its workloads running (inferred from Argo CD behavior; Claude reached the same conclusion on [gitops#206](https://github.com/spudossity/gitops/issues/206#issuecomment-8252383769)). Adding the finalizer in the same PR as the deletion does not help, because the finalizer must be on the live Application before it is deleted. No imperative `kubectl`.

### Namespace safety

`Prune=false` only stops pruning during sync. Resources kept when an Application is deleted need `Delete=false` ([Argo CD sync options](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/)). So once `otel-backend` has the finalizer, deleting it would cascade-delete the `observability` Namespace, and with it otel-collector, unless the Namespace carries `Delete=false` or belongs to another Application.

Decision: move ownership of the Namespace to `otel-collector`, and protect it with `Delete=false` during the handover.

| Step | PR | Change | Gate before next step |
| --- | --- | --- | --- |
| 1 | gitops prepare | Add `resources-finalizer.argocd.argoproj.io` to `otel-backend`. Change the Namespace annotation to `argocd.argoproj.io/sync-options: Prune=false,Delete=false`. | Live `otel-backend` Application shows the finalizer, and the live Namespace shows `Delete=false` (Lead Engineer checks). |
| 2 | gitops removal (revised #207) | Delete `clusters/aks-eastus2-01/platform/apps/otel-backend.yaml` and `apps/otel-backend/`. Move `namespace.yaml`, with `Prune=false,Delete=false`, to `apps/otel-collector/base/namespace.yaml` and list it in `apps/otel-collector/base/kustomization.yaml`. Drop the otel-lgtm exporter and env var, the mirror entry and the port-forward, as #207 does. | otel-backend gone, `observability` and otel-collector present, all apps Synced/Healthy. |
| 3 | none | otel-collector syncs the Namespace and takes over its tracking annotation (inferred; default annotation tracking). | Namespace tracked by `otel-collector`. |

Between steps 1 and 3, `Delete=false` keeps the Namespace if the cascade runs before otel-collector adopts it. Do not remove `Delete=false` later; it costs nothing.

### `lead-engineer-webhook` ExternalSecret

**Measured:** the only consumer of the `observability/lead-engineer-webhook` Secret is the otel-lgtm container (`lgtm-deployment.yaml:54-57`). Argo CD notifications read `$lead-engineer-webhook-url` and `$lead-engineer-webhook-token` from `argocd-notifications-secret` in `argocd` (`bootstrap/argocd/values.yaml:46-48,53-58`), which is created out of band and is a different Secret. Grafana Cloud reads the webhook URL and secret from Key Vault directly (`infra:modules/grafana-alerting/main.tf:10-18`). Decision: delete the ExternalSecret with otel-backend. Its `creationPolicy: Owner` removes the target Secret.

### What else disappears with otel-lgtm

| Item | Where it lives after removal | Status |
| --- | --- | --- |
| 7 alert rules | Cloud, `modules/grafana-alerting`, all unpaused | Measured in Cloud. Nothing to move. |
| Contact point and notification policy | Cloud, same module | Measured in Cloud. |
| `StewardScheduleOverdue` | Cloud rule uses the Argo CD guard expr and `noDataState: OK` (`modules/grafana-alerting/main.tf:58,166`) | Measured in Cloud. No night or weekend paging. The in-cluster `noDataState: Alerting` copy (`rules-dependency-steward.yaml:33`) goes away with otel-lgtm. No mute timing needed, and the module has none. |
| Telemetry export | Collector already dual-exports to Cloud | Measured in repo. Not blocking. |
| Scrape targets | Collector `prometheus` receiver (`otel-collector-cluster.yaml:46-76`) | Unchanged. otel-lgtm is not a scrape target. |
| Dashboards | Only in gitops until the infra PR applies | See ordering. |
| In-cluster Grafana UI and port-forward | Grafana Cloud UI | Replaced. |

### Ordering with dashboards

Nothing must land first. The dashboards PR and the gitops PRs can run in parallel, as Justin asked. If removal merges first, the dashboards are absent from both places until the infra PR applies; the JSON stays recoverable from gitops `0dc1116`. The removal PR is blocked only by the prepare PR being merged and synced.

## Failure model

| Failure | Detection | Handling |
| --- | --- | --- |
| Removal merged before the finalizer is live | otel-lgtm pods still run, no Application | Do not use kubectl. Lead Engineer decides; prevention is the sync gate after step 1. |
| Namespace lacks `Delete=false` at deletion | `observability` Terminating, collector gone | Prevented by step 1 gate. |
| Dashboard UID collision in Cloud | Apply fails with `overwrite = false` | Stop and ask Architect; do not set `overwrite = true`. |
| Dashboard edited in the Grafana Cloud UI | The next `tofu apply` fails on a version mismatch when `overwrite = false`, because the server has a newer version (inferred from the provider schema) | Re-export the dashboard and bring the intended change into infra through a PR, or revert the UI change and re-apply. Dashboards as code in infra are the source of truth. Keep `overwrite = false`. |
| Panel shows no data in Cloud | Visual check | Compare with the known ratio-metric gap before treating it as a remap bug. |
| Collector export errors after dropping `otlphttp` | Collector logs, Cloud ingest | Roll back the removal PR. |

## Security and identity

- Infra applies dashboards with the existing Grafana Cloud service account token from Key Vault `grafana-cloud-sa-token` (`live/_envcommon/grafana-cloud.hcl:10-13`). No new secret.
- The dashboards contain no credentials.
- Deleting the ExternalSecret removes one copy of the webhook secret from the cluster. The Key Vault source stays.

## Observability

- Collector pipelines export to `[otlphttp/grafana_cloud]` only.
- Alerts stay the 7 Cloud rules. No alert changes.
- Dashboards: 6 in Cloud, folders Platform (5) and Gatekeeper (1).

## Rollout and rollback

Rollout order:
1. In parallel: infra dashboards PR; gitops prepare PR.
2. After the prepare PR is merged and synced, and the live checks pass: gitops removal PR.
3. After removal and dashboards are both merged: docs cleanup.

Rollback:
- Infra: revert the dashboards PR; the apply deletes the 6 dashboards.
- Gitops removal: revert it. Argo recreates otel-lgtm from `apps/otel-backend`. The Namespace stays declared, now from otel-collector; if the revert restores it to otel-backend too, drop one copy so only one Application declares it.
- Prepare PR: revert only before removal merges.

## Draft gitops#207 against this design

| #207 change | Verdict |
| --- | --- |
| Deletes `clusters/aks-eastus2-01/platform/apps/otel-backend.yaml` with no finalizer added first | Wrong as a single PR. Keep the deletion, but only after the prepare PR is synced. |
| Deletes `apps/otel-backend/base/namespace.yaml` (`Prune=false`) and does not move it | Wrong. Move it to `apps/otel-collector/base/` with `Prune=false,Delete=false`. |
| Deletes `apps/otel-backend/base/external-secret.yaml` (`lead-engineer-webhook`) | Right. Only otel-lgtm used it. |
| Deletes the alert rules, contact point, notification policy and dashboards with `apps/otel-backend` | Right for alerts. Dashboards are copied to infra separately. |
| Collector pipelines export only to `otlphttp/grafana_cloud`; removes `OTLP_BACKEND_ENDPOINT` | Right. |
| Removes the `grafana/otel-lgtm:0.44.0` mirror entry and the Grafana port-forward in `scripts/dev-access.sh` | Right. |
| Leaves agent collector unchanged | Right. It has no otel-lgtm reference. |

## Docs cleanup

| File | Section | Change |
| --- | --- | --- |
| `architecture/overview.md:113` | External Secrets | Drop `observability/lead-engineer-webhook` from current ExternalSecrets. |
| `architecture/overview.md:114` | Temporal dev server | `scripts/dev-access.sh` port-forwards Argo CD and Temporal UI only. |
| `architecture/overview.md:117-130` | Observability stack | Remove otel-backend, in-cluster Grafana and its alerting; describe collector export to Grafana Cloud, Cloud dashboards from `infra:modules/grafana-dashboards`, and the 7 Cloud rules from `modules/grafana-alerting`. |
| `operations/dependency-steward.md:103-108` | Alert (docs#46 notes) | Keep only the Grafana Cloud rule. Remove the in-cluster rule and the "differ on purpose" note. |
| `operations/dependency-steward.md:126` | Operations | Remove Grafana at `localhost:3000`. |
| `operations/dependency-steward.md:131` | `StewardScheduleOverdue` fired | "or Grafana has no `steward_schedule_overdue` data" becomes "or the steward stopped reporting while the cluster is up". |
| `architecture/designs/dependency-steward-temporal-schedule.md:177-183` | Alert paragraph (docs#46 notes) | Keep the Cloud rule as the only rule; mark the in-cluster copy removed. |
| `architecture/inventory.md:53,70` | Generated | No manual edit. `update-inventory.yml` regenerates it. |

[agent-framework#43](https://github.com/spudossity/agent-framework/issues/43): re-point, do not close. The idea, a read-only templated metrics, logs and traces tool, does not depend on otel-lgtm. Change its target to the Grafana Cloud Prometheus, Loki and Tempo query APIs, and drop the single-pod stress risk, which was specific to otel-lgtm. **Measured:** agent-framework has no otel-lgtm reference; `AgentSdk` exports to `OTEL_EXPORTER_OTLP_ENDPOINT`. No code change.

[gitops#185](https://github.com/spudossity/gitops/issues/185): re-scope to `kube-system` only. The agent filelog exclude today is only the agent's own logs (`otel-collector-agent.yaml:56-57`); the otel-lgtm exclusion was never added.

## Verification plan

- **Infra:** `tofu test` in `modules/grafana-alerting` (mocked providers) asserts 6 `grafana_dashboard` resources, folder per dashboard, `overwrite = false`, and that the rendered JSON has no `"uid": "prometheus"`, `"uid": "loki"` or `"uid": "tempo"` and keeps `"uid": "temporal"`. In addition, run a real `terragrunt init` and `terragrunt plan` in `live/dev/grafana-cloud`: 6 `grafana_dashboard` creates, no changes to existing alerting resources. After apply, the Cloud API lists the 6 UIDs in the right folders, and the post-apply render check in sub-issue 1 passes.
- **Gitops prepare:** diff touches only the two files. CI `Validate manifests` passes. Live check by Lead Engineer.
- **Gitops removal:** `kubectl kustomize apps/otel-collector/overlays/aks-eastus2-01` renders the Namespace with `Delete=false`. `git grep -nE 'otel-lgtm|otel-backend|OTLP_BACKEND'` returns nothing outside `CHANGELOG.md`. Live: otel-backend Application and otel-lgtm pods gone, `observability` and otel-collector present, all apps Synced/Healthy, no collector export errors.
- **Docs:** `git grep -niE 'otel-lgtm|otel-backend|localhost:3000'` in docs returns only CHANGELOG, inventory and this design.

## Sub-issues

One issue per repo per PR. Lead Engineer files them.

| # | Repo | Title | Blocked by |
| --- | --- | --- | --- |
| 1 | infra | Cloud dashboards as code in `modules/grafana-dashboards` | docs#47 merged |
| 2 | gitops | Prepare otel-backend deletion: resources finalizer and Namespace `Delete=false` | docs#47 merged |
| 3 | gitops | Remove otel-lgtm (revise #207 for gitops#206) | #2 merged and synced |
| 4 | docs | Docs cleanup to Grafana Cloud only | #1 and #3 merged |
| 5 | agent-framework#43 | Re-point to Grafana Cloud (issue edit by Lead Engineer, no PR) | none |

### 1. infra: Cloud dashboards as code

Files: new `modules/grafana-dashboards/{main.tf,variables.tf,outputs.tf,versions.tf,dashboards/*.json}`; `modules/grafana-alerting/main.tf` (module call); `modules/grafana-alerting/tests/grafana_alerting.tftest.hcl` (assertions); `live/_envcommon/grafana-cloud.hcl:18` (Terragrunt source), all in the same PR.
- Copy the 6 JSONs byte-for-byte from gitops `0dc1116`.
- Implement the module contract above. No new folders. Change `live/_envcommon/grafana-cloud.hcl:18` to `source = "${get_repo_root()}/modules//grafana-alerting"` in this PR.
- Accept: `tofu test` passes with the assertions in the verification plan.
- Accept, before merge, in addition to the module test: a real `terragrunt init` succeeds in `live/dev/grafana-cloud`, and `terragrunt plan` there shows only the 6 `grafana_dashboard` creates plus any other intended change, with no changes to existing alerting resources. Runs: whoever has the credentials to read `grafana-cloud-sa-token` from Key Vault and the Terraform state, a builder or Lead Engineer; post the plan summary on the PR. **Measured:** PR CI (`infra/.github/workflows/ci.yml`, `tofu-verify`) has no plan job. DevOps can manually dispatch the existing `infra/.github/workflows/deploy-dev.yml` with `action: plan` and `unit: grafana-cloud` on the PR branch. Adding an automatic PR plan job would be DevOps work and is not part of this issue.
- Accept, after apply, with the cluster on: each of the 6 dashboards loads in Grafana Cloud and its panels return data, except the known empty `k8s_pod_phase_ratio` and `k8s_container_ready_ratio` panels.

### 2. gitops: prepare otel-backend deletion

Files: `clusters/aks-eastus2-01/platform/apps/otel-backend.yaml`, `apps/otel-backend/base/namespace.yaml`.
- Add `metadata.finalizers: [resources-finalizer.argocd.argoproj.io]` to the Application.
- Set the Namespace annotation to `Prune=false,Delete=false`.
- Accept: diff is those two files only; CI passes.

### 3. gitops: remove otel-lgtm

Start from #207 and change:
- Move `apps/otel-backend/base/namespace.yaml` to `apps/otel-collector/base/namespace.yaml`, keep `Prune=false,Delete=false`, and add it to `apps/otel-collector/base/kustomization.yaml`.
- Keep every other #207 change.
- Accept: kustomize renders the Namespace from the collector overlay; grep check from the verification plan is clean; CI passes.

### 4. docs: cleanup to Grafana Cloud only

Files and sections: the Docs cleanup table. Accept: docs grep check passes.

## Open questions

For Lead Engineer, live cluster state:
1. After the prepare PR syncs, does the live `otel-backend` Application carry the resources finalizer, and does the live `observability` Namespace carry `Delete=false`?
2. Does `argocd-notifications-secret` in `argocd` exist with keys `lead-engineer-webhook-url` and `lead-engineer-webhook-token`? The repo only shows it is created out of band.
3. Is any live resource in `observability` not managed by `otel-backend` or `otel-collector`?
4. After removal, is the Namespace tracked by `otel-collector`, and are otel-collector and all apps Synced/Healthy?
