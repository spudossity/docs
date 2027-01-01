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
| A network policy engine is enabled: `network_plugin = azure`, `network_plugin_mode = overlay`, `network_policy = cilium`, `network_data_plane = cilium`. NetworkPolicies and CiliumNetworkPolicies are enforced. No custom VNet or subnet is configured; AKS uses its managed VNet (IPv4-only). | infra `modules/aks/main.tf:73-83`, asserted in `modules/aks/tests/aks.tftest.hcl:85-88` | measured |
| Temporal admits gRPC 7233 from namespaces labeled `spudossity.io/domain: workloads`. | `apps/temporal/base/networkpolicy.yaml:14-21` | measured |
| CI already renders every workload overlay and checks it with gator, and validates Applications, ApplicationSets and AppProjects. | `.github/workflows/ci.yml:157-192`, `scripts/check-gator.py`, `scripts/validate-applications.py` | measured |

## Goals and non-goals

Goals: a domain is a named boundary. Each domain gets its own AppProject limited to its namespaces, a namespace label that policies select on, default-deny networking for new workloads, a per-namespace quota that workloads cannot edit, a guard that every workload pod has an ingress and egress NetworkPolicy, and a recorded decision on stateful domains. The 6 agent workloads move into the `agents` domain without downtime.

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
- `namespaceResourceBlacklist`: `argoproj.io/*`, plus core `ResourceQuota` and `LimitRange` (`{group: '', kind: ResourceQuota}`, `{group: '', kind: LimitRange}`). Workloads cannot create, modify, or delete their own namespace quotas; quota ownership lives in `AppProject/domain-namespaces` (see ResourceQuota and LimitRange below).

**Project selection: one ApplicationSet per domain, with explicit overlay paths.** Turn `dev-workloads` into the `agents` ApplicationSet, keeping its name in `clusters/aks-eastus2-01/dev/apps/workloads.yaml`. Its directories generator lists the 6 overlays explicitly, one `path:` per app, keeps the `_template` exclusion, and sets `spec.project: agents` and `spudossity.io/domain: agents`. A new app adds one `path:` line. A new domain adds one ApplicationSet and one AppProject.

Rejected: a matrix of the directories generator and a files generator reading `domain.json`. The matrix pairs every directory with every file unless a join key matches, and the two generators share no natural key (inferred from Argo CD generator semantics). The explicit list needs no join and is readable in review. `domain.json` stays as the workload's declaration, and CI checks that the ApplicationSet listing an app uses the project named in its `domain.json`.

The validator `scripts/validate-applications.py:339-340` currently requires any ApplicationSet that scans `workloads/` to set `spec.project: apps`. It must change to: the project equals the domain of every listed overlay, read from `domain.json`.

## Labels

| Object | Label | Set by |
| --- | --- | --- |
| Namespace `<app>-<env>` | `spudossity.io/domain: <domain>` | namespace manifest in `clusters/aks-eastus2-01/dev/namespaces/` |
| Application `dev-<app>` | `spudossity.io/domain: <domain>`, `spudossity.io/alerts: enabled` | ApplicationSet template |
| Pods | no domain label | not needed: cross-namespace policy selects namespaces |

Enforcement is CI, not Gatekeeper. `scripts/validate-applications.py` does not read namespace manifests or `domain.json` today; extend it to discover `clusters/*/dev/namespaces/*.yaml` and `workloads/*/domain.json` itself, so the CI workflow file does not change. It checks: every namespace in `clusters/*/dev/namespaces/` has a domain label; the label equals `workloads/<app>/domain.json`; the namespace is a destination of AppProject `<domain>` and of no other domain project; each app overlay is listed in exactly one domain ApplicationSet whose project is that domain. A Gatekeeper required-label constraint would add a template and constraint for a property that only Git writes, and namespaces are written only by `domain-namespaces`. CI is the smaller guard.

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

Add `workloads/_template/base/networkpolicy.yaml`: a policy named `default-deny` with `podSelector: {}`, `policyTypes: [Ingress, Egress]`, and only two egress allows, both of allowed peer form (a): DNS on 53 to `namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: kube-system}}`, and the cluster collector on 4317 to `namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: observability}}` combined in the same peer with `podSelector: {matchLabels: {app.kubernetes.io/name: otel-collector-cluster-collector}}`. No ingress. Everything else is added by the workload in its own policy, as the 6 agents already do. Temporal, MCP, A2A and internet egress are opt-in, matching the template's existing commented `TEMPORAL_ADDRESS`.

Do not put a domain-wide allow (`namespaceSelector: spudossity.io/domain: agents`) in the template. NetworkPolicies are additive, so it would widen the per-peer rules the agents have today.

Cross-domain traffic is denied by default because a default-deny policy allows nothing that is not listed, and no listed peer is in another domain. A workload that wants a cross-domain call must name that namespace, which is visible in review.

Internet egress: plain NetworkPolicy cannot match hostnames, and Cilium FQDN policy is not in use (inferred: no `toFQDNs` in the repo). The existing rule, `0.0.0.0/0` on TCP 443 minus private and link-local ranges, is accepted for v1. It stops egress into the cluster and node network but not to an arbitrary public host.

Azure endpoints and private endpoints: no workload pod egress to Azure is declared today, so the template adds none. Public Azure endpoints can use the v1 TCP 443 internet rule. **Private endpoints:** Azure Private Endpoints allocate RFC1918 VNet IPs, which the v1 `0.0.0.0/0` `except` list blocks (inferred from CIDR exclusion). No custom VNet or subnet exists in `spudossity/infra` today (measured: `modules/aks/main.tf:73-83` uses AKS-managed networking). Any future workload using a private endpoint (for example TCP 443 or 5432) must add an explicit `ipBlock` egress allow for that private endpoint's subnet CIDR in its own NetworkPolicy.

## Guard: every workload pod has a NetworkPolicy

| Option | Assessment |
| --- | --- |
| (a) Referential Gatekeeper constraint with sync | Needs a `Config` sync of NetworkPolicy, and a namespace is created before its workload syncs (namespaces are wave 0, workloads wave 5), so admission races. Also checks the cluster, not the PR. |
| (b) CI check on rendered overlays | `scripts/check-gator.py:113-125` already renders every `workloads/*/overlays/<cluster>/<env>` and expands every pod controller (`Deployment`, `StatefulSet`, `DaemonSet`, `ReplicaSet`, `ReplicationController`, `Job`, `CronJob`) into a synthesized `Pod`. Extend it with the exact pod-coverage and peer-allowlist check below. Checks the PR before merge with no workflow file change. |
| (c) Audit only | Reports, does not prevent. |

Decision: **(b)**. It is the smallest option that blocks an uncovered pod or a disallowed peer before merge.

### Specification for `scripts/check-gator.py`

Run `check_network_policies(rel, docs)` on each overlay's expanded `docs` (all resources in `docs` have `metadata.namespace` set by `expand()`). Fail the overlay if any check fails.

**Allowed peers (allowlist).** Every ingress and egress rule must have at least one peer, and every peer must be exactly one of:

- **(a) One named namespace:** `namespaceSelector` containing only `matchLabels`, with exactly one key `kubernetes.io/metadata.name` and a non-empty value. `matchExpressions` is not allowed. The same peer may also have a `podSelector`, either empty or with `matchLabels` only.
- **(b) Same namespace:** a `podSelector` alone, with no `namespaceSelector`. `{podSelector: {}}` selects all pods in the policy's own namespace.
- **(c) `ipBlock`:** one of two forms:
  - Any IPv4 CIDR other than `0.0.0.0/0`, with a prefix length of **`/8` or longer**. The minimum of `/8` is Architect's addition to the peer allowlist specified by Lead Engineer; it prevents combining `0.0.0.0/1` and `128.0.0.0/1` to cover every address (test 9).
  - `0.0.0.0/0`, only on egress, only when `except` is exactly `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` and `169.254.0.0/16`, and only when the rule's `ports` is exactly `[{protocol: TCP, port: 443}]`. `orchestrator`, `specialist` and `mcp-gateway` use this form.

Everything else fails in both directions, including a rule with no peers, an empty rule `{}`, unknown fields, and every IPv6 CIDR (including `::/0`); IPv6 is not supported by the guard in v1. A default-deny policy with no rules has no peers to check and passes this part. The template's DNS and OTel egress peers are form (a).

```text
pods = [d for d in docs if d.kind == "Pod"]
nps  = [d for d in docs if d.kind == "NetworkPolicy"]

# Effective policyTypes per Kubernetes spec:
# if spec.policyTypes is present, use it; else ["Ingress"] + (["Egress"] if spec.egress is not None else []).

# 1. Every rule of every NetworkPolicy uses only allowed peers (allowlist):
PRIVATE = {"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"}

def is_map(x): return isinstance(x, dict)

def valid_labels(x):
  return is_map(x) and all(isinstance(k, str) and k and isinstance(v, str) for k, v in x.items())

def ipv4_cidr(x):
  # returns an IPv4Network, or None for IPv6, missing prefix, or malformed CIDRs
  if not isinstance(x, str) or "/" not in x: return None
  try: return ipaddress.IPv4Network(x, strict=True)
  except ValueError: return None

def allowed_peer(peer, direction, rule):
  if not is_map(peer): return False
  keys = set(peer)
  # (a) one named namespace, optional podSelector
  if keys in ({"namespaceSelector"}, {"namespaceSelector", "podSelector"}):
    ns = peer["namespaceSelector"]
    if not (is_map(ns) and set(ns) == {"matchLabels"}): return False
    ml = ns["matchLabels"]
    if not (valid_labels(ml) and set(ml) == {"kubernetes.io/metadata.name"}): return False
    if not ml["kubernetes.io/metadata.name"]: return False
    if "podSelector" in peer:
      ps = peer["podSelector"]
      if not (is_map(ps) and (ps == {} or (set(ps) == {"matchLabels"} and valid_labels(ps["matchLabels"])))): return False
    return True
  # (b) same namespace
  if keys == {"podSelector"}:
    return is_map(peer["podSelector"]) and set(peer["podSelector"]) <= {"matchLabels", "matchExpressions"}
  # (c) ipBlock
  if keys == {"ipBlock"}:
    ib = peer["ipBlock"]
    if not (is_map(ib) and "cidr" in ib and set(ib) <= {"cidr", "except"}): return False
    net = ipv4_cidr(ib["cidr"])
    if net is None: return False
    if "except" in ib:
      if not isinstance(ib["except"], list) or any(ipv4_cidr(x) is None for x in ib["except"]): return False
    if ib["cidr"] == "0.0.0.0/0":
      return (direction == "egress"
              and len(ib.get("except", [])) == 4 and set(ib.get("except", [])) == PRIVATE
              and rule.get("ports") == [{"protocol": "TCP", "port": 443}])
    return net.prefixlen >= 8
  return False

for np in nps:
  for direction, key in (("ingress", "from"), ("egress", "to")):
    for rule in (np.spec.get(direction) or []):
      if not is_map(rule) or not set(rule) <= {key, "ports"}:
        FAIL(f"{np.metadata.name}: invalid {direction} rule or unknown field")
        continue
      peers = rule.get(key)
      if not isinstance(peers, list) or not peers:
        FAIL(f"{np.metadata.name}: {direction} rule has no peers")
        continue
      for peer in peers:
        if not allowed_peer(peer, direction, rule):
          FAIL(f"{np.metadata.name}: {direction} peer is not in the allowlist: {peer}")

# 2. Every Cilium policy is restricted. Cilium policies are additive with NetworkPolicies.
API_EGRESS = {toEntities: ["kube-apiserver"], toPorts: [{ports: [{port: "443", protocol: "TCP"}]}]}
for d in docs:
  if d.kind == "CiliumClusterwideNetworkPolicy":
    FAIL(f"{d.metadata.name}: CiliumClusterwideNetworkPolicy is not allowed")
  elif d.kind == "CiliumNetworkPolicy":
    # top-level fields: apiVersion, kind, metadata, spec, specs only
    entries = ([d.spec] if "spec" in d else []) + (d.specs if "specs" in d else [])
    FAIL if entries is empty, or if "specs" is present and is not a non-empty list
    for e in entries:                      # accept spec or specs; check every entry
      FAIL unless e has only endpointSelector and egress, endpointSelector is a non-empty
           selector with only matchLabels/matchExpressions, and e.egress is a non-empty
           list in which every rule == API_EGRESS

# 3. Every rendered Pod must be covered by both Ingress and Egress policies in its namespace.
# Only kind NetworkPolicy counts as coverage; a CiliumNetworkPolicy never counts.
# selector_matches(sel, labels): False if sel has any key other than matchLabels and
# matchExpressions (for example matchLabel); True if sel is {} or absent; else all matchLabels match
# and all matchExpressions (In, NotIn, Exists, DoesNotExist) match.
for pod in pods:
  same_ns = [np for np in nps if np.metadata.namespace == pod.metadata.namespace]
  matching = [np for np in same_ns if selector_matches(np.spec.podSelector, pod.metadata.labels or {})]
  if not any("Ingress" in effective_policy_types(np) for np in matching):
    FAIL(f"Pod {pod.metadata.name} has no Ingress NetworkPolicy")
  if not any("Egress" in effective_policy_types(np) for np in matching):
    FAIL(f"Pod {pod.metadata.name} has no Egress NetworkPolicy")
```

Required test cases in CI (acceptance criteria):
1. **Uncovered pod fails:** overlay with two Deployments where a NetworkPolicy selects only one.
2. **Allow-all `[{}]` fails:** overlay with `ingress: [{}]` or `egress: [{}]`.
3. **Unrestricted `0.0.0.0/0` egress fails:** overlay with egress `ipBlock: {cidr: 0.0.0.0/0}` missing `ports` or missing `except`.
4. **Missing `Egress` fails:** overlay whose NetworkPolicy has `policyTypes: [Ingress]` only.
5. **Covered pod passes:** overlay with default-deny (`podSelector: {}`, `policyTypes: [Ingress, Egress]`) or matching `podSelector` plus valid v1 443 `0.0.0.0/0` egress. An ingress peer `{podSelector: {}}` with no `namespaceSelector` also passes.
6. **Empty `namespaceSelector` fails:** overlay with an ingress `from` peer or an egress `to` peer of `{namespaceSelector: {}}`, checked alone, with `podSelector: {}`, and with a `podSelector` that has labels.
7. **Ingress `0.0.0.0/0` fails:** overlay with an ingress peer `{ipBlock: {cidr: 0.0.0.0/0}}`, checked alone and with the four private/link-local exclusions and TCP 443.
8. **`namespaceSelector` `matchExpressions` fails:** overlay with an ingress or egress peer `{namespaceSelector: {matchExpressions: [{key: kubernetes.io/metadata.name, operator: Exists}]}}`.
9. **Split `/1` CIDR fails:** overlay with peers `{ipBlock: {cidr: 0.0.0.0/1}}` and `{ipBlock: {cidr: 128.0.0.0/1}}`, checked on ingress and egress. This covers the Architect addition of a minimum `/8` prefix.
10. **Template DNS and OTel peers pass:** overlay with egress to `{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: kube-system}}}` on UDP/TCP 53 and to `{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: observability}}, podSelector: {matchLabels: {app.kubernetes.io/name: otel-collector-cluster-collector}}}` on TCP 4317.

**Cilium policies.** Cilium policies are additive, so a CiliumNetworkPolicy (CNP) or CiliumClusterwideNetworkPolicy (CCNP) could widen access past a guard that checks only `kind: NetworkPolicy`. A CCNP is always rejected. A CNP is allowed only as a non-empty `endpointSelector` with egress that is exactly `toEntities: [kube-apiserver]` on TCP 443. The guard accepts `spec` or `specs` and checks every entry; an empty `specs` fails. A CNP never counts as pod coverage. Selector keys are strict: only `matchLabels` and `matchExpressions`; unknown keys such as `matchLabel` don't match anything.

Required Cilium and selector tests, as implemented in [gitops#241](https://github.com/spudossity/gitops/blob/e73f80d/scripts/test_check_gator.py) (`scripts/test_check_gator.py`): `test_real_cnp_shape_passes`, `test_real_workload_cnp_files_pass`, `test_clusterwide_cnp_fails`, `test_cnp_ingress_fails`, `test_cnp_other_entities_fail`, `test_cnp_other_peer_kinds_fail`, `test_cnp_other_ports_or_protocols_fail`, `test_cnp_unknown_fields_fail`, `test_cnp_without_egress_fails`, `test_unknown_selector_key_does_not_cover_pod`.

The ingress design's NetworkPolicy exceptions ([`architecture/designs/ingress.md`](ingress.md), [gitops#245](https://github.com/spudossity/gitops/issues/245)) are plain NetworkPolicy only and fall under the same CNP/CCNP rules.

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

### Ownership and sync boundary

Evaluated options:
- **(a) Per-domain namespaces app in `AppProject/agents`:** rejected. Argo CD's `namespaceResourceBlacklist` applies per AppProject, not per Application, so allowing `ResourceQuota`/`LimitRange` in `agents` lets any workload Application edit its own quota.
- **(b) Dedicated `AppProject/domain-namespaces`:** **chosen.** One small admin project (`clusters/aks-eastus2-01/platform/projects/domain-namespaces.yaml`) owns `Namespace`, `ResourceQuota`, and `LimitRange` for all workload namespaces.
  - `sourceRepos`: `https://github.com/spudossity/gitops.git`.
  - `destinations`: explicit list of all workload namespaces (`agent-registry-dev`, `cluster-meta-dev`, `dependency-steward-dev`, `mcp-gateway-dev`, `orchestrator-dev`, `specialist-dev`), server `https://kubernetes.default.svc`. No `*`, no platform namespaces.
  - `clusterResourceWhitelist`: `[{group: '', kind: Namespace}]`.
  - `namespaceResourceWhitelist`: `[{group: '', kind: ResourceQuota}, {group: '', kind: LimitRange}]`. Because this is a whitelist, `domain-namespaces` cannot deploy workloads, Services, Secrets, or NetworkPolicies.
  - `AppProject/agents` blacklists `ResourceQuota` and `LimitRange`, so workloads cannot create or edit quotas.
  - `AppProject/platform` stays unchanged (still limited to the 8 platform namespaces), so `validate-applications.py:291-298` is never tripped while `apps` still exists.
- **(c) Widen `platform`:** rejected. Widening `platform` to workload namespaces mixes platform and workload destinations and trips `validate-applications.py:291-298` while `apps` exists.

**Application and Kustomize layout:**
- Move `Application/dev-namespaces` (`clusters/aks-eastus2-01/dev/apps/namespaces.yaml`) from `project: platform` to `project: domain-namespaces`, and set `spec.destination.namespace: agent-registry-dev` (replacing `namespace: argocd`) as an Argo anchor only. Argo CD v3.6.7 `IsDestinationPermitted` (`util/argo/argo.go:758`) denies an empty namespace. Every ResourceQuota and LimitRange in `dev/namespaces/` sets `metadata.namespace: <app>-dev` explicitly; `Namespace` is cluster-scoped. A dedicated `argocd` destination is rejected because it would let the project set quotas on `argocd`. Keep `Prune=false` and `sync-wave: "0"`.
- Add `clusters/aks-eastus2-01/dev/namespaces/kustomization.yaml` listing the 6 `*-dev.yaml` namespaces and 6 `*-dev-quota.yaml` files (each setting `metadata.namespace: <app>-dev` on its `ResourceQuota` and `LimitRange`). Remove `directory: { exclude: '*.example' }` from `namespaces.yaml` because Kustomize includes only listed `resources:` and ignores `_template.yaml.example`.
- CI's existing `Validate Kustomize overlays` step (`.github/workflows/ci.yml:162-170`) discovers every `kustomization.yaml` via `git ls-files`, so `kubectl kustomize clusters/aks-eastus2-01/dev/namespaces` runs automatically with no workflow edit.
- Extend `scripts/validate-applications.py`. Today `main()` at lines 316-320 treats an omitted `destination.namespace` as `""`, and `destination_permitted()` (lines 182-200) rejects it because no `domain-namespaces` destination matches `""`. Keep rejecting an empty or omitted namespace: `destination_permitted()` rejects it for every Application, matching Argo CD. In `main()`, run `check_rendered_namespaces()` for every Application in project `domain-namespaces`. It renders `spec.source.path` with `kubectl kustomize` and requires every namespaced resource to set an explicit `metadata.namespace` that is one of the project's destinations (`ResourceQuota`, `LimitRange`; only `Namespace` is cluster-scoped in this directory, and any other kind fails). A render error also fails.

Defaults for the `agents` domain, per namespace (headroom is inferred, to fit a rolling update surge of one extra pod):

- ResourceQuota: `requests.cpu: 250m`, `requests.memory: 512Mi`, `limits.cpu: 1`, `limits.memory: 1Gi`, `pods: 4`.
- LimitRange, container: default request `50m`/`64Mi`, default limit `250m`/`256Mi`. A LimitRange is required alongside the ResourceQuota: a cpu/memory quota rejects pods that don't set resources unless a LimitRange supplies defaults. The validator must require one ResourceQuota and one LimitRange per workload namespace (follow-up row 9).

Override per domain: a domain uses its own values in its namespaces' `*-quota.yaml` files. No shared object or patch layer. A namespace that needs more changes its own file.

## ADR: stateful domains

ADR location exists: `architecture/decisions/`. The ADR is `architecture/decisions/0003-stateful-domains.md`, status Proposed. Summary: recommend an external managed database; keep `block-persistent-disks` unchanged.

## Migration of the 6 agent workloads

**Temporal safety invariant:** at every step of the migration, every `spudossity.io/domain` label value present on any live workload namespace must already be allowed in `apps/temporal/base/networkpolicy.yaml`. Because `dev-namespaces` (`sync-wave: "0"`) and `temporal` (`sync-wave: "3"`) are independent Applications, Temporal's accept-both change must land and sync in an earlier PR before any namespace is relabeled.

Order, one gitops PR each, all in place:

1. **Prerequisites (additive, zero live impact):** add `AppProject/agents` (with `ResourceQuota`/`LimitRange` blacklisted), add `AppProject/domain-namespaces` (whitelisting `Namespace`, `ResourceQuota`, `LimitRange` for the 6 `*-dev` namespaces), and update `apps/temporal/base/networkpolicy.yaml` to allow **both** `spudossity.io/domain: workloads` and `spudossity.io/domain: agents`.
   - *Post-merge gate before step 2:* verify `projects` and `temporal` Applications are `Synced`/`Healthy` in Argo CD.
   - *Invariant check:* live namespaces = `{workloads}`; Temporal allows `{workloads, agents}`.
2. **Switch ApplicationSet project:** add `workloads/*/domain.json` (including `_template`), switch `dev-workloads` to `project: agents`, label `agents`, and explicit 6-overlay path list, and update `scripts/validate-applications.py` for domain projects. Keep the ApplicationSet name `dev-workloads` and generated Application names `dev-<app>`: renaming either deletes and recreates generated Applications, and pruning would delete their resources (inferred from ApplicationSet ownership). Changing `spec.project` is an in-place update once `AppProject/agents` exists (step 1).
   - *Post-merge gate:* verify all 6 `dev-<app>` Applications are `Synced`/`Healthy` in project `agents`.
3. **Relabel namespaces:** change `clusters/aks-eastus2-01/dev/namespaces/*.yaml` and `_template.yaml.example` from `workloads` to `agents`, update the stale `workloads` comment in `workloads/_template/base/deployment.yaml:28`, and extend `scripts/validate-applications.py` to verify namespace domain labels match `domain.json`.
   - *Invariant check:* live namespaces = `{agents}`; Temporal allows `{workloads, agents}`. No 7233 drop occurs because Temporal already synced `agents` in step 1.
4. **Move `dev-namespaces` and add quotas:** move `dev-namespaces` to `project: domain-namespaces` with `destination.namespace: agent-registry-dev` as an Argo anchor only, add `clusters/aks-eastus2-01/dev/namespaces/kustomization.yaml` and the 6 `*-dev-quota.yaml` manifests (every ResourceQuota and LimitRange sets `metadata.namespace` explicitly), and extend `validate-applications.py` to reject an empty or omitted destination namespace for every Application, require a quota per workload namespace, and validate manifest `metadata.namespace` against AppProject destinations for every `domain-namespaces` Application. Quota values exceed current usage, so no pod is rejected.
5. **Template NetworkPolicy and CI guard:** add `workloads/_template/base/networkpolicy.yaml` and the pod-coverage + peer-allowlist guard in `scripts/check-gator.py` with negative/positive tests. The 6 agents already have policies, so nothing changes for them.
6. **Retire legacy `apps` and `workloads`:** remove `spudossity.io/domain: workloads` from `apps/temporal/base/networkpolicy.yaml`, delete `clusters/aks-eastus2-01/platform/projects/apps.yaml`, and drop the legacy `apps` branch from `scripts/validate-applications.py`.
   - *Invariant check:* live namespaces = `{agents}`; Temporal allows `{agents}`.

No pod restart is caused by a label, project, or quota change (inferred). NetworkPolicy has no audit mode. None is needed: the agents are already default-deny, and the template policy applies only to new workloads.

Rollback: revert the PR. Labels and project return to `apps`/`workloads`. (If rolling back step 3 after step 6, revert step 6 first so Temporal accepts `workloads` again.)

Verification per workload, after each step that touches it: Application `Synced`/`Healthy` in project `agents`; namespace label `agents`; A2A calls succeed (orchestrator to specialist, specialist to mcp-gateway and cluster-meta, dependency-steward to mcp-gateway); Temporal workflows still run for orchestrator, specialist and dependency-steward; telemetry still arrives in Grafana Cloud (GenAI Agents dashboard).

## Sub-issue split

Lead Engineer files these after this design merges. One issue, one repo, one PR.

| # | Repo | Title | Files | Acceptance (CI-checkable) | Blocked by | Owner |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | docs | Design: domain boundaries | `architecture/designs/domain-boundaries.md`, `architecture/decisions/0003-stateful-domains.md` | docs CI lint passes | none | Architect |
| 2 | gitops | Add `agents` and `domain-namespaces` AppProjects; Temporal accepts `agents` | `platform/projects/agents.yaml`, `platform/projects/domain-namespaces.yaml`, `apps/temporal/base/networkpolicy.yaml` | `validate-applications.py` passes; `agents` blacklists `ResourceQuota`/`LimitRange`; `domain-namespaces` whitelists only `Namespace`/`ResourceQuota`/`LimitRange`; Temporal ingress lists both `workloads` and `agents`. Post-merge: `projects` and `temporal` Synced/Healthy | 1 | Claude builder |
| 3 | gitops | Switch `dev-workloads` to `agents` project with `domain.json` | `dev/apps/workloads.yaml`, `workloads/*/domain.json`, `scripts/validate-applications.py` | validator fails if an app's ApplicationSet project differs from its `domain.json` or a domain project lists another domain's namespace; all 6 Applications render under `agents` | 2 | Claude builder |
| 4 | gitops | Relabel namespaces to `agents` and update template comment | `dev/namespaces/*.yaml`, `dev/namespaces/_template.yaml.example`, `workloads/_template/base/deployment.yaml`, `scripts/validate-applications.py` | validator fails if any namespace domain label differs from `domain.json`; all 6 namespaces carry `spudossity.io/domain: agents` | 3 | Claude builder |
| 5 | gitops | Move `dev-namespaces` to `domain-namespaces` and add per-namespace quotas | `dev/apps/namespaces.yaml`, `dev/namespaces/kustomization.yaml`, `dev/namespaces/*-dev-quota.yaml`, `scripts/validate-applications.py` | `kubectl kustomize clusters/aks-eastus2-01/dev/namespaces` succeeds in CI; validator fails if a workload namespace has no quota; CI runs four named tests: `test_omitted_destination_namespace_fails` (empty or omitted `destination.namespace`: fails), `test_domain_namespaces_app_resources_in_permitted_namespaces_pass` (all resources in permitted namespaces: passes), `test_domain_namespaces_app_resource_in_nonpermitted_namespace_fails` (one resource in a non-permitted namespace: fails), and `test_domain_namespaces_app_resource_without_namespace_fails` (namespaced resource without `metadata.namespace`: fails) | 4 | Claude builder |
| 6 | gitops | Template default-deny NetworkPolicy and `check-gator.py` guard | `workloads/_template/base/networkpolicy.yaml`, `workloads/_template/base/kustomization.yaml`, `scripts/check-gator.py` | CI runs and passes all 10 guard test cases and the Cilium and selector tests (`test_real_cnp_shape_passes`, `test_real_workload_cnp_files_pass`, `test_clusterwide_cnp_fails`, `test_cnp_ingress_fails`, `test_cnp_other_entities_fail`, `test_cnp_other_peer_kinds_fail`, `test_cnp_other_ports_or_protocols_fail`, `test_cnp_unknown_fields_fail`, `test_cnp_without_egress_fails`, `test_unknown_selector_key_does_not_cover_pod`): uncovered pod fails, `[{}]` fails, unrestricted `0.0.0.0/0` egress fails, missing `Egress` fails, covered pod with valid v1 443 egress passes, empty `namespaceSelector: {}` fails on ingress and egress, ingress `0.0.0.0/0` fails, `namespaceSelector` `matchExpressions` `Exists` fails, split `/1` CIDR fails, template DNS and OTel peers pass | 4 | Claude builder |
| 7 | gitops | Retire `apps` project and `workloads` label value | `platform/projects/apps.yaml`, `apps/temporal/base/networkpolicy.yaml`, `scripts/validate-applications.py` | validator passes with no `apps` project; `git grep 'spudossity.io/domain: workloads'` returns 0 matches | 3, 4, 5, 6 | Claude builder |
| 8 | docs | Overview: document domain boundaries | `architecture/overview.md` | docs CI passes; overview covers: (1) domain model (`spudossity.io/domain`, `domain.json`, per-domain AppProject, `domain-namespaces` quota ownership), (2) how to onboard a new domain, (3) NetworkPolicy baseline and `check-gator.py` guard, (4) per-namespace quota/LimitRange defaults, (5) link to ADR 0003 | 7 | Claude builder |
| 9 | gitops | Require one ResourceQuota and one LimitRange per workload namespace | `scripts/validate-applications.py` | validator fails if any workload namespace lacks a ResourceQuota or lacks a LimitRange; CI tests cover failure for a namespace with a ResourceQuota and no LimitRange, and success when every workload namespace has both | 5 | Claude builder |

Row 9 is a follow-up sub-issue for Lead Engineer to file.

No infra sub-issue: Cilium policy is already enabled, and the ADR does not provision a database.

## Failure model

| Failure | Detection | Handling |
| --- | --- | --- |
| `domain.json` missing or unknown domain | CI validator | PR fails |
| Application project not permitted for its namespace | Argo CD sync error; validator | fix destinations |
| ApplicationSet switched before AppProject syncs | transient `OutOfSync` / unknown-project | prevented by splitting #2 and #3 with post-merge gate |
| Namespace relabeled before Temporal allows `agents` | Temporal 7233 connection failures | prevented by landing Temporal accept-both in #2 before #4 |
| Workload attempts to create or edit its own quota | Argo CD sync rejection (`agents` blacklist) | edit `dev/namespaces/*-dev-quota.yaml` instead |
| Quota too small | pods Pending, `FailedCreate` events | raise that namespace's quota file |

## Security and identity

No identity changes. Domain projects and `domain-namespaces` only read the gitops repo. Workload projects cannot touch `ResourceQuota` or `LimitRange`; `domain-namespaces` cannot deploy workloads. Workload ServiceAccounts and RBAC are unchanged.

## Observability

No new signals. Existing Argo CD health alerts and Grafana Cloud dashboards verify the migration.

## Rollout and rollback

See migration. Each step is one revertible PR.

## Verification plan

- CI validator checks listed in the sub-issue table.
- Negative fixtures: wrong project, missing domain label, missing quota, unpermitted manifest namespace, uncovered pod, rule with no peers, empty `namespaceSelector: {}`, `namespaceSelector` with `matchExpressions`, ingress `0.0.0.0/0`, unrestricted `0.0.0.0/0` egress, split `/1` CIDR, missing `Egress` policyType.
- Live checks listed under migration verification.

## Open questions

- None blocking. Justin may want to confirm the ADR recommendation (external managed database) before a stateful domain is scheduled.

## Addendum (2027-01-01)

[docs#65](https://github.com/spudossity/docs/issues/65). The text above is corrected in place.

1. **Anchor namespace.** `dev-namespaces` now sets `destination.namespace: agent-registry-dev`, and the validator rejects an empty or omitted destination for every Application. The previous rule to omit it is wrong: Argo CD v3.6.7 denies an empty namespace ([gitops#240 DevOps review](https://github.com/spudossity/gitops/pull/240#pullrequestreview-6584073795)).
2. **Cilium policies and strict selectors.** The NetworkPolicy guard now rejects CCNPs, allows CNPs only for kube-apiserver egress on TCP 443, and treats unknown selector keys as matching nothing. The previous guard checked only `kind: NetworkPolicy`, and Cilium policies are additive ([gitops#241 Code Reviewer review](https://github.com/spudossity/gitops/pull/241#pullrequestreview-6584060954)).
3. **LimitRange.** Every workload namespace needs both a ResourceQuota and a LimitRange (follow-up row 9). The validator previously required only the ResourceQuota ([gitops#240 Architect review](https://github.com/spudossity/gitops/pull/240#pullrequestreview-6584063080)).
4. **Ingress cross-reference.** The ingress design's NetworkPolicy exceptions follow the same CNP/CCNP rules ([gitops#245](https://github.com/spudossity/gitops/issues/245)).

## Addendum (2027-01-01): games domain

[docs#74](https://github.com/spudossity/docs/issues/74). Cross-reference for the [games design](games.md#2-domain-and-admission); the text above is unchanged.

1. **Second domain.** `games` is a second domain beside `agents`, for the public games hub and Sudoku. It has one workload `games`, one namespace `games-dev` labeled `spudossity.io/domain: games`, one AppProject `games` (no cluster resources, `"games": []` in `DOMAIN_CLUSTER_RESOURCES`) and one ApplicationSet `dev-games` that generates one Application. The hub and games are not agents, so the namespace is not labeled `agents`.
2. **Same rules.** One namespace per app per env, the same ResourceQuota and LimitRange values as the `agents` defaults, and a `default-deny` NetworkPolicy with no egress and one ingress peer (form (a)) from the gateway on TCP 8080. The NetworkPolicy allowlist needs no games entry.
3. **Shared lines.** Admission to the public Gateway adds `games` to the `https` listener selector. Temporal still admits only `agents`.
4. **Tests.** The validator and the gateway, project and validate-applications tests derive their expectations from both domains. `scripts/test_games_footprint.py` keeps games references confined to the removal list in the games design.
