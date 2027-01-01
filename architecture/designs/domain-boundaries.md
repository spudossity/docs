# Design: Domain boundaries in the cluster

- **Status:** Draft
- **Parent Feature issue:** [spudossity/.github#64](https://github.com/spudossity/.github/issues/64)
- **Conformance sign-off:** pending

Labels: **measured** means read from the repo at the SHA named below. **inferred** means reasoned from manifests or docs, not observed live.

Sources (measured): gitops `ef5d8ed`, infra `2f4370a`, docs `1cdc5a0`.

## Context

The audit in .github#64 is confirmed, with one correction.

| Finding | Evidence | Label |
| --- | --- | --- |
| Every workload namespace and the `dev-workloads` ApplicationSet carry `spudossity.io/domain: workloads`. | `clusters/aks-eastus2-01/dev/namespaces/*.yaml:7`, `clusters/aks-eastus2-01/dev/apps/workloads.yaml:26` | measured |
| One AppProject `apps` serves all workloads. Its destinations are `*` minus the platform namespaces, so it can deploy into any workload namespace, including a future second domain's. | `clusters/aks-eastus2-01/platform/projects/apps.yaml:16-38` | measured |
| `workloads/_template` has no NetworkPolicy. | `workloads/_template/base/kustomization.yaml` lists only the Deployment and Service | measured |
| **Correction:** all 6 agent workloads already ship an ingress+egress NetworkPolicy that selects their pods, so each is already default-deny with explicit allows. Only a workload copied from the template starts open. | `workloads/<app>/base/networkpolicy.yaml` for all 6 | measured |
| No ResourceQuota or LimitRange exists for workloads. The only ResourceQuota is inside the Gatekeeper upstream manifest. | repo-wide grep | measured |
| `block-persistent-disks` denies PVCs, StatefulSets with `volumeClaimTemplates`, and Pod volumes backed by `persistentVolumeClaim`, `ephemeral`, `azureDisk`, `azureFile` or `csi`. Its only exception mechanism is `excludedNamespaces`, set to `kube-system`, `kube-public`, `kube-node-lease`. | `apps/gatekeeper-policies/base/constraints/block-persistent-disks.yaml:19-22`, `apps/gatekeeper-policies/base/templates/block-persistent-disks.yaml` | measured |
| A network policy engine is enabled: `network_plugin = azure`, `network_plugin_mode = overlay`, `network_policy = cilium`, `network_data_plane = cilium`. NetworkPolicies and CiliumNetworkPolicies are enforced. | infra `modules/aks/main.tf:73-77`, asserted in `modules/aks/tests/aks.tftest.hcl:85-88` | measured |
| Temporal admits gRPC 7233 from namespaces labeled `spudossity.io/domain: workloads`. | `apps/temporal/base/networkpolicy.yaml:14-21` | measured |
| CI already renders every workload overlay and checks it with gator, and validates Applications, ApplicationSets and AppProjects. | `.github/workflows/ci.yml:157-192`, `scripts/check-gator.py`, `scripts/validate-applications.py` | measured |

## Goals and non-goals

Goals: a domain is a named boundary. Each domain gets its own AppProject limited to its namespaces, a namespace label that policies select on, default-deny networking for new workloads, a per-namespace quota, a guard that a workload namespace has a NetworkPolicy, and a recorded decision on stateful domains. The 6 agent workloads move into the `agents` domain without downtime.

Non-goals: designing Odoo or any ERP; adding a database; FQDN egress policy; per-domain alerting rules; changing the platform add-ons' own isolation.

## Domain model

| Question | Decision |
| --- | --- |
| Label key | Keep `spudossity.io/domain`. It already exists and Temporal already selects on it. |
| Values | A domain name: `agents` now. `workloads` is retired as a value. A future domain picks a new value, for example `erp`. |
| Where it lives | The **Namespace** is the source of truth, because NetworkPolicy `namespaceSelector` reads namespace labels. The ApplicationSet stamps the same value on the generated Application for visibility. The AppProject is named after the domain. |
| How a workload declares its domain | A file `workloads/<app>/domain.json` with `{"domain": "agents"}`. The path stays `workloads/<app>/overlays/<cluster>/<env>/`, as the standing layout rule requires, so the domain cannot go in the path. |
| Domain and env | Independent. Namespaces stay `<app>-<env>`, one per app per env. No domain × env namespaces: that would merge apps and lose the per-app policies that exist today. The domain label is the same across envs. |

`workloads/_template/domain.json` carries `{"domain": "agents"}` as the example for copies. CI skips `_*` directories.

## AppProject per domain and project selection

**AppProject `agents`**, new file `clusters/aks-eastus2-01/platform/projects/agents.yaml`, modeled on `apps.yaml`:

- `sourceRepos`: `https://github.com/spudossity/gitops.git` only, no wildcards or negations.
- `destinations`: one explicit entry per namespace of the domain, server `https://kubernetes.default.svc`: `agent-registry-dev`, `cluster-meta-dev`, `dependency-steward-dev`, `mcp-gateway-dev`, `orchestrator-dev`, `specialist-dev`. No `*` and no negations. A new app in the domain adds its namespace here in the same PR that adds the namespace.
- `clusterResourceWhitelist: []`.
- `namespaceResourceBlacklist`: `argoproj.io/*`, same as `apps`. Nothing more is needed: ResourceQuota, LimitRange and NetworkPolicy are namespaced and belong to the workload.

**Project selection: one ApplicationSet per domain, with explicit overlay paths.** Turn `dev-workloads` into the `agents` ApplicationSet, keeping its name in `clusters/aks-eastus2-01/dev/apps/workloads.yaml`. Its directories generator lists the 6 overlays explicitly, one `path:` per app, keeps the `_template` exclusion, and sets `spec.project: agents` and `spudossity.io/domain: agents`. A new app adds one `path:` line. A new domain adds one ApplicationSet and one AppProject.

Rejected: a matrix of the directories generator and a files generator reading `domain.json`. The matrix pairs every directory with every file unless a join key matches, and the two generators share no natural key (inferred from Argo CD generator semantics). The explicit list needs no join and is readable in review. `domain.json` stays as the workload's declaration, and CI checks that the ApplicationSet listing an app uses the project named in its `domain.json`.

The validator `scripts/validate-applications.py:339-340` currently requires any ApplicationSet that scans `workloads/` to set `spec.project: apps`. It must change to: the project equals the domain of every listed overlay, read from `domain.json`.

## Labels

| Object | Label | Set by |
| --- | --- | --- |
| Namespace `<app>-<env>` | `spudossity.io/domain: <domain>` | namespace manifest in `clusters/aks-eastus2-01/dev/namespaces/` |
| Application `dev-<app>` | `spudossity.io/domain: <domain>`, `spudossity.io/alerts: enabled` | ApplicationSet template |
| Pods | no domain label | not needed: cross-namespace policy selects namespaces |

Enforcement is CI, not Gatekeeper. `scripts/validate-applications.py` does not read namespace manifests or `domain.json` today; extend it to discover `clusters/*/dev/namespaces/*.yaml` and `workloads/*/domain.json` itself, so the CI workflow file does not change. It checks: every namespace in `clusters/*/dev/namespaces/` has a domain label; the label equals `workloads/<app>/domain.json`; the namespace is a destination of AppProject `<domain>` and of no other domain project; each app overlay is listed in exactly one domain ApplicationSet whose project is that domain. A Gatekeeper required-label constraint would add a template and constraint for a property that only Git writes, and namespaces are written only by the `platform` project. CI is the smaller guard.

NetworkPolicy and alerting use: Temporal selects the domain label (below). Argo CD notifications select `spudossity.io/alerts!=disabled` (`bootstrap/argocd/values.yaml:97`), not the domain, so alerting is unchanged. Per-domain alert routing is out of scope.

## NetworkPolicy

### Actual traffic (measured from manifests)

| Source | Destination | Port | Where |
| --- | --- | --- | --- |
| all 6 | DNS in `kube-system` | UDP/TCP 53 | each `networkpolicy.yaml` |
| all 6 | `otel-collector-cluster-collector` in `observability` | TCP 4317 | each `networkpolicy.yaml`; env `OTEL_EXPORTER_OTLP_ENDPOINT` |
| orchestrator, specialist, dependency-steward | `temporal` | TCP 7233 | egress rules; `TEMPORAL_ADDRESS` |
| orchestrator | specialist, dependency-steward, agent-registry | TCP 8080 | `orchestrator/base/networkpolicy.yaml` |
| specialist | cluster-meta, mcp-gateway, agent-registry | TCP 8080 | `specialist/base/networkpolicy.yaml` |
| dependency-steward | mcp-gateway | TCP 8080 | `dependency-steward/base/networkpolicy.yaml` |
| agent-registry | orchestrator, specialist, dependency-steward | TCP 8080 | `agent-registry/base/networkpolicy.yaml` (health checks, inferred) |
| orchestrator, specialist, mcp-gateway | internet | TCP 443, `0.0.0.0/0` except `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16` | egress rules |
| agent-registry, mcp-gateway | kube-apiserver | TCP 443 | `ciliumnetworkpolicy.yaml`, `toEntities: [kube-apiserver]` |
| pods | Azure Key Vault | none | External Secrets Operator reads Key Vault, not the workload pods (inferred from `ExternalSecret` usage) |
| pods | ACR | none | image pulls are done by the node, not the pod (inferred) |

A2A and MCP calls cross namespaces: each agent has its own namespace. They are already allowed per peer by name.

### Template policy

Add `workloads/_template/base/networkpolicy.yaml`: a policy named `default-deny` with `podSelector: {}`, `policyTypes: [Ingress, Egress]`, and only two egress allows: DNS to `kube-system` on 53, and the cluster collector in `observability` on 4317. No ingress. Everything else is added by the workload in its own policy, as the 6 agents already do. Temporal, MCP, A2A and internet egress are opt-in, matching the template's existing commented `TEMPORAL_ADDRESS`.

Do not put a domain-wide allow (`namespaceSelector: spudossity.io/domain: agents`) in the template. NetworkPolicies are additive, so it would widen the per-peer rules the agents have today.

Cross-domain traffic is denied by default because a default-deny policy allows nothing that is not listed, and no listed peer is in another domain. A workload that wants a cross-domain call must name that namespace, which is visible in review.

Internet egress: plain NetworkPolicy cannot match hostnames, and Cilium FQDN policy is not in use (inferred: no `toFQDNs` in the repo). The existing rule, `0.0.0.0/0` on TCP 443 minus private and link-local ranges, is accepted for v1. It stops egress into the cluster and node network but not to an arbitrary public host.

Azure endpoints: no workload pod egress to Azure is declared, so the template adds none. A future domain that needs one uses the same 443 internet rule.

## Guard: every workload namespace has a NetworkPolicy

| Option | Assessment |
| --- | --- |
| (a) Referential Gatekeeper constraint with sync | Needs a `Config` sync of NetworkPolicy, and a namespace is created before its workload syncs (namespaces are wave 0, workloads wave 5), so admission races. Also checks the cluster, not the PR. |
| (b) CI check on rendered overlays | `scripts/check-gator.py` already renders every `workloads/*/overlays/<cluster>/<env>`. Extend it: fail if the rendered output has no NetworkPolicy with both `Ingress` and `Egress` in `policyTypes` and an empty or matching `podSelector`. Checks the PR before merge. Git is the only writer, and Argo CD self-heals drift. |
| (c) Audit only | Reports, does not prevent. |

Decision: **(b)**. It is the smallest option that blocks a workload without a default-deny policy. It extends a script CI already runs, so no workflow file changes. The check is on the overlay, which is what lands in the namespace.

## ResourceQuota and LimitRange

Measured per-pod resources, 1 replica each:

| Workload | CPU request | Memory request | CPU limit | Memory limit |
| --- | --- | --- | --- | --- |
| agent-registry | 50m | 64Mi | 250m | 128Mi |
| cluster-meta | 50m | 64Mi | 250m | 128Mi |
| dependency-steward | 50m | 128Mi | 250m | 256Mi |
| mcp-gateway | 50m | 128Mi | 250m | 256Mi |
| orchestrator | 50m | 128Mi | 250m | 256Mi |
| specialist | 50m | 128Mi | 250m | 256Mi |

Placement: per workload namespace, because each app has its own namespace. Files live next to the namespace manifests, `clusters/aks-eastus2-01/dev/namespaces/<app>-dev-quota.yaml`, synced by `dev-namespaces` in the `platform` project. Workloads cannot edit their own quota.

Defaults for the `agents` domain, per namespace (headroom is inferred, to fit a rolling update surge of one extra pod):

- ResourceQuota: `requests.cpu: 250m`, `requests.memory: 512Mi`, `limits.cpu: 1`, `limits.memory: 1Gi`, `pods: 4`.
- LimitRange, container: default request `50m`/`64Mi`, default limit `250m`/`256Mi`.

Override per domain: a domain uses its own values in its namespaces' quota files. No shared object or patch layer. A namespace that needs more changes its own file.

## ADR: stateful domains

ADR location exists: `architecture/decisions/`. The ADR is `architecture/decisions/0003-stateful-domains.md`, status Proposed. Summary: recommend an external managed database; keep `block-persistent-disks` unchanged.

## Migration of the 6 agent workloads

Order, one gitops PR each, all in place:

1. Add AppProject `agents` with the 6 destinations. Nothing references it yet.
2. Add `domain.json` to each workload. Switch `dev-workloads` to project `agents` and label `agents`. Keep the ApplicationSet name `dev-workloads` and the generated Application names `dev-<app>`: renaming either deletes and recreates the generated Applications, and pruning would delete their resources (inferred from ApplicationSet ownership). A second domain later gets its own ApplicationSet, and its overlays are removed from this one's path list in the same PR. Changing an Application's `spec.project` is an in-place update; Argo CD does not recreate the Application's resources (inferred from Argo CD treating project as a spec field). The destination must already be permitted by `agents`, which step 1 ensures.
3. In the same PR as step 2 or before the relabel: add `spudossity.io/domain: agents` to Temporal's ingress alongside `workloads`. Then relabel the 6 namespaces to `agents`. Doing it in this order means Temporal never rejects the agents.
4. Add quotas and LimitRanges. Values are above current usage, so no pod is rejected.
5. Add the template NetworkPolicy and the CI guard. The 6 agents already have policies, so nothing changes for them.
6. Remove `workloads` from Temporal's ingress. Delete AppProject `apps` once no Application uses it.

No pod restart is caused by a label, project, or quota change (inferred). NetworkPolicy has no audit mode. None is needed: the agents are already default-deny, and the template policy applies only to new workloads.

Rollback: revert the PR. Labels and project return to `apps`/`workloads`.

Verification per workload, after each step that touches it: Application `Synced`/`Healthy` in project `agents`; namespace label `agents`; A2A calls succeed (orchestrator to specialist, specialist to mcp-gateway and cluster-meta, dependency-steward to mcp-gateway); Temporal workflows still run for orchestrator, specialist and dependency-steward; telemetry still arrives in Grafana Cloud (GenAI Agents dashboard).

## Sub-issue split

Lead Engineer files these after this design merges. One issue, one repo, one PR.

| # | Repo | Title | Files | Acceptance (CI-checkable) | Blocked by | Owner |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | docs | Design: domain boundaries | `architecture/designs/domain-boundaries.md`, `architecture/decisions/0003-stateful-domains.md` | docs CI lint passes | none | Architect |
| 2 | gitops | Domain `agents`: AppProject, ApplicationSet project, `domain.json`, validator | `platform/projects/agents.yaml`, `dev/apps/workloads.yaml`, `workloads/*/domain.json`, `scripts/validate-applications.py` | validator fails if an app's project differs from its `domain.json`, or a domain project lists a namespace of another domain; all Applications render | 1 | Claude builder |
| 3 | gitops | Relabel namespaces to `agents`, Temporal accepts `agents` | `dev/namespaces/*.yaml`, `_template.yaml.example`, `apps/temporal/base/networkpolicy.yaml` | validator fails on a namespace whose domain label differs from `domain.json`; Temporal ingress lists `agents` | 2 | Claude builder |
| 4 | gitops | ResourceQuota and LimitRange per workload namespace | `dev/namespaces/*-quota.yaml` | `kubectl kustomize` renders; validator fails if a workload namespace has no quota | 3 | Claude builder |
| 5 | gitops | Template default-deny NetworkPolicy and CI guard | `workloads/_template/base/networkpolicy.yaml`, `scripts/check-gator.py` | gator step fails on a rendered workload overlay with no ingress+egress NetworkPolicy; a negative fixture proves it | 3 | Claude builder |
| 6 | gitops | Retire `apps` project and `workloads` label value | `platform/projects/apps.yaml`, `apps/temporal/base/networkpolicy.yaml` | validator passes with no `apps` project; no manifest contains `spudossity.io/domain: workloads` | 2, 3, 4, 5 | Claude builder |
| 7 | docs | Overview: domain boundaries | `architecture/overview.md` | docs CI passes | 6 | Claude builder |

No infra sub-issue: Cilium policy is already enabled, and the ADR does not provision a database.

## Failure model

| Failure | Detection | Handling |
| --- | --- | --- |
| `domain.json` missing or unknown domain | CI validator | PR fails |
| Application project not permitted for its namespace | Argo CD sync error; validator | fix destinations |
| Namespace relabeled before Temporal allows `agents` | Temporal connection failures | order in migration; Temporal lists both during transition |
| Quota too small | pods Pending, `FailedCreate` events | raise that namespace's quota file |

## Security and identity

No identity changes. Domain projects only read the gitops repo. Workload ServiceAccounts and RBAC are unchanged.

## Observability

No new signals. Existing Argo CD health alerts and Grafana Cloud dashboards verify the migration.

## Rollout and rollback

See migration. Each step is one revertible PR.

## Verification plan

- CI validator checks listed in the sub-issue table.
- Negative fixtures: wrong project, missing domain label, overlay without NetworkPolicy.
- Live checks listed under migration verification.

## Open questions

- None blocking. Justin may want to confirm the ADR recommendation (external managed database) before a stateful domain is scheduled.
