# Design: Ingress with an in-cluster Gateway API controller

- **Status:** Draft
- **Parent Feature issue:** [spudossity/.github#65](https://github.com/spudossity/.github/issues/65)
- **Conformance sign-off:** pending
- **ADR:** [ADR 0004: In-cluster Gateway API ingress on a static public IP](../decisions/0004-ingress-in-cluster-gateway.md)

Labels: **measured** means read from the repo at the SHA named below or from a cited source on 2027-01-01. **inferred** means reasoned from manifests or docs, not observed live. **guess** means unverified.

Sources (measured): gitops `ae1338c`, infra `2f4370a`, docs `b5781cb`.

## Context

Nothing in AKS accepts traffic from the internet today. Workloads are ClusterIP only. Gatekeeper `block-load-balancer` denies every `Service` of type `LoadBalancer` outside its excluded namespaces, and it is enforced with `deny` (`gitops/apps/gatekeeper-policies/base/constraints/block-load-balancer.yaml`, `overlays/aks-eastus2-01/enforcement-patch.yaml:58-62`, measured). The Argo CD values say "No Azure LoadBalancer / public IP" (`gitops/bootstrap/argocd/values.yaml:26`, measured).

Justin picked the roughly $4/month in-cluster option: a Gateway API controller running in the cluster, behind a `type: LoadBalancer` Service on a static Standard public IP that uses the AKS Standard Load Balancer. Azure Application Gateway for Containers, nightly teardown of a gateway, WAF, Cloudflare Tunnel and ingress-nginx are all out of scope.

The cluster is `aks-infra-dev` (Terragrunt name, `infra/live/_envcommon/aks.hcl:38`; the gitops directory is `clusters/aks-eastus2-01`). It runs 3 `Standard_D2s_v5` nodes (`infra/live/dev/env.hcl:3-4`, measured). It starts at 13:17 UTC and stops at 23:23 UTC, Monday to Friday (`infra/.github/workflows/aks-schedule.yml:5-6`, measured). That is 7:17 AM to 5:23 PM CT while CT is on standard time.

Domain boundaries (spudossity/.github#64) is partly landed. `AppProject/agents` and `AppProject/domain-namespaces` are merged (gitops#235). The `dev-workloads` switch (gitops#230, PR #237) is merged. The namespace relabel to `agents` (gitops#231, PR #239) is merged, and all six `*-dev` namespaces now have `spudossity.io/domain: agents` (gitops `7098810`, measured). The NetworkPolicy guard (gitops#233) is still open (measured). This design builds on the peer allowlist in `domain-boundaries.md` and depends on gitops#233.

## Goals and non-goals

Goals:

- One HTTPS entry point for the cluster, on an Azure-generated hostname now and a custom domain later.
- Nothing is reachable from the internet unless an app opts in explicitly.
- TLS from Let's Encrypt, automated by cert-manager.
- The HTTPRoute contract stays the same if the front door later moves to AGC.
- Cost stays near the static IP price.

Non-goals:

- AGC, WAF, Cloudflare, ingress-nginx.
- Authentication at the gateway. Apps that need auth do it themselves. An exposed app must authenticate its own requests; the gateway adds no auth in v1.
- gRPC, TCP or UDP routes.
- Exposing any specific app. The first app opt-in is a later, separate change.

## Decision summary

| Topic | Decision |
| --- | --- |
| Controller | Envoy Gateway v1.10.1, platform add-on `apps/gateway`, vendored from the pinned chart |
| Gateway API CRDs | Standard channel, vendored in gitops. Not the AKS managed installation, not the chart's experimental bundle |
| Cilium Gateway API | Skipped. Cilium stays the NetworkPolicy data plane only |
| Front door | Envoy Service `type: LoadBalancer` on static Standard IP `pip-aks-infra-dev-ingress` in `rg-infra-dev`, DNS label on the IP |
| Hostname parameter | One gitops file, `apps/gateway/hostname/hostname.yaml`, in its own kustomization, fanned out by kustomize replacements; local-config only |
| TLS | cert-manager, Let's Encrypt HTTP-01 through the Gateway API solver |
| Exposure | Default closed. An HTTPRoute needs label `spudossity.io/expose: "true"`, enforced by check-gator |
| Cost | About $3.65/month, the static IP only (see Cost) |

## Controller choice

### Cilium Gateway API: skipped

AKS runs Azure CNI Overlay with the Cilium data plane: `network_plugin = "azure"`, `network_plugin_mode = "overlay"`, `network_policy = "cilium"`, `network_data_plane = "cilium"` (`infra/modules/aks/main.tf:73-76`, measured). AKS clusters with the Cilium data plane do not run kube-proxy ([AKS, Azure CNI Powered by Cilium FAQ](https://learn.microsoft.com/en-us/azure/aks/azure-cni-powered-by-cilium), measured).

Cilium's own Gateway API support lists as a prerequisite: "Cilium must be configured with the kube-proxy replacement, using `kubeProxyReplacement=true`" ([Cilium Gateway API docs](https://docs.cilium.io/en/stable/network/servicemesh/gateway-api/gateway-api/), measured). AKS does not document a supported way to turn on Cilium's Gateway API controller or to set that flag on its managed Cilium (inferred: no such option appears in the AKS Cilium docs). So Cilium Gateway API is not a supported choice on this cluster. Cilium keeps enforcing NetworkPolicy, which this design relies on.

AKS also offers managed Gateway API CRDs (`--enable-gateway-api`) and an app routing Istio Gateway implementation, both GA since AKS release 2026-04-28 ([AKS engineering blog](https://blog.aks.azure.com/2026/03/18/app-routing-gateway-api), measured). The managed installation "only installs and manages the Gateway API CRDs", and "AKS support only applies when you use the Managed Gateway API installation with a supported AKS add-on or extension" ([AKS managed Gateway API](https://learn.microsoft.com/en-us/azure/aks/managed-gateway-api), measured). It also allows only the standard channel. We skip both: vendoring the CRDs in gitops keeps them pinned and needs no cluster feature change, and the Istio implementation is outside the brief's two candidates.

### Envoy Gateway vs NGINX Gateway Fabric

| Criterion | Envoy Gateway | NGINX Gateway Fabric |
| --- | --- | --- |
| Latest release (measured, GitHub releases) | v1.10.1, 2026-12-10 | v2.9.2, 2026-12-09 |
| Conformance (measured) | Gateway API v1.6 report, EG v1.9.0: HTTP, GRPC and TLS profiles pass core and extended, 0 failed ([report](https://github.com/kubernetes-sigs/gateway-api/tree/main/conformance/reports/v1.6/envoy-gateway)) | Gateway API v1.7 report, NGF 2.9.0: HTTP, GRPC, TLS, TCP and UDP profiles pass core and extended, 0 failed ([report](https://github.com/kubernetes-sigs/gateway-api/tree/main/conformance/reports/v1.7/nginx-nginx-gateway-fabric)) |
| Service settings | `EnvoyProxy` sets Service `type` (default LoadBalancer), annotations, `externalTrafficPolicy` (default `Local`) and `loadBalancerSourceRanges` ([EnvoyProxy API](https://gateway.envoyproxy.io/docs/api/extension_types/), [Customize EnvoyProxy](https://gateway.envoyproxy.io/docs/tasks/operations/customize-envoyproxy/), measured) | Chart values `nginx.service.type`, `externalTrafficPolicy` (default `Local`), `loadBalancerSourceRanges` (chart v2.9.2 `values.yaml`, measured) |
| Footprint | Control plane requests 100m CPU / 256Mi memory, memory limit 1024Mi, 1 replica (chart v1.10.1 `values.yaml`, measured). Envoy proxy defaults are not set in chart values | Control plane and data plane `resources: {}` by default (chart v2.9.2 `values.yaml`, measured), so requests must be set explicitly |
| Stateless | Controller and proxy hold config in memory from the Kubernetes API. TLS Secret lives in etcd | Control plane and NGINX hold config in memory. TLS Secret lives in etcd |

Both pass conformance, both are stateless, and both can run the Service as LoadBalancer or ClusterIP with `Local` traffic policy. Neither has a decisive advantage on those points.

**Pick: Envoy Gateway.** Reasons:

1. Its Service settings, including `type: ClusterIP` for rollback, are set on one `EnvoyProxy` resource in git, next to the Gateway.
2. Its control plane ships with resource requests, which suits the small cluster and the `container-resources` policy.

NGINX Gateway Fabric is a sound fallback if Envoy Gateway fails the verification plan. The HTTPRoute contract does not change either way.

No ingress-nginx: the Ingress API is not used, and AKS managed NGINX support ends after November 2026 ([AKS engineering blog](https://blog.aks.azure.com/2026/03/18/app-routing-gateway-api), measured).

## Components and data flow

```mermaid
flowchart LR
    C[Internet client] -->|443 TLS, 80 ACME or redirect| PIP[Static Standard IP<br/>pip-aks-infra-dev-ingress]
    PIP --> LB[AKS Standard Load Balancer]
    LB --> SVC[Envoy Service<br/>type LoadBalancer, Local]
    SVC --> EP[Envoy proxy pods<br/>namespace gateway]
    EP -->|HTTPRoute per app| APP[App Service<br/>namespace *-dev]
    CM[cert-manager<br/>HTTP-01 solver HTTPRoute] -.-> EP
```

Namespaces:

- `envoy-gateway-system`: Envoy Gateway control plane.
- `gateway`: the `Gateway`, the `EnvoyProxy`, the generated Envoy proxy pods and Service, the `Certificate`, and the platform redirect `HTTPRoute`.

Both are platform namespaces, synced by platform Applications in `AppProject/platform`. `AppProject/platform` whitelists cluster resources explicitly (`clusters/aks-eastus2-01/platform/projects/platform.yaml:34-54`, measured) and does not list `GatewayClass` or `ClusterIssuer`. Add `gateway.networking.k8s.io/GatewayClass`, `gateway.envoyproxy.io` cluster-scoped kinds if any are rendered, and `cert-manager.io/ClusterIssuer`. Also add destinations `envoy-gateway-system` and `gateway`.

## Front door: static IP and LoadBalancer Service

**Where the IP lives.** Put `pip-aks-infra-dev-ingress` in the cluster resource group `rg-infra-dev`, next to the existing outbound IP `pip-aks-infra-dev-outbound` (`infra/modules/aks/main.tf:1-4`, measured). The cluster uses a user-assigned control plane identity, `id-aks-infra-dev` (`main.tf:15-24`, measured). The outbound IP already grants that identity `Network Contributor` scoped to the IP (`main.tf:26-31`, measured). The ingress IP repeats that pattern.

The alternative is the node resource group. AKS gives its control plane identity Contributor on the node resource group, so an IP there needs no role assignment ([AKS static IP](https://learn.microsoft.com/en-us/azure/aks/static-ip), measured). We do not use it: the node resource group is managed by AKS, and the repo already keeps its BYO IP and role assignment in `rg-infra-dev`. If the IP were in the node RG, recreating the cluster would delete it.

IP settings (OpenTofu): `sku = "Standard"`, `allocation_method = "Static"`, same zones pattern as the outbound IP, and `domain_name_label`. A DNS label maps `<label>.<location>.cloudapp.azure.com` to the IP ([Azure public IP addresses](https://learn.microsoft.com/en-us/azure/virtual-network/ip-services/public-ip-addresses), measured). Label: `spudossity-aks-eastus2-01-dev`, giving `spudossity-aks-eastus2-01-dev.eastus2.cloudapp.azure.com`. The label must be unique in the region; if it is taken, the infra apply fails and the label changes.

New Terragrunt unit `infra/live/dev/ingress-ip/`, separate from the AKS unit so the IP can stay while other AKS settings change. Outputs: IP name, resource group, address, FQDN.

**Service settings**, on `EnvoyProxy/gateway` in namespace `gateway`, referenced by `Gateway/public` `spec.infrastructure.parametersRef` (same namespace, so no cross-namespace reference):

```yaml
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata:
  name: gateway
  namespace: gateway
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyDeployment:
        container:
          image: crspudossity.azurecr.io/mirror/docker.io/envoyproxy/envoy:distroless-v1.40.2@sha256:09ca6f2140a61ad8df11779a4a30d52b48433d444466328494f9188c9c35eded
      envoyService:
        type: LoadBalancer        # ClusterIP until the exposure step, and for rollback
        name: public-gateway
        labels:
          spudossity.io/ingress-entrypoint: "true"
        externalTrafficPolicy: Local
        annotations:
          service.beta.kubernetes.io/azure-pip-name: pip-aks-infra-dev-ingress
          service.beta.kubernetes.io/azure-load-balancer-resource-group: rg-infra-dev
```

- `envoyDeployment.container.image` pins the Envoy proxy to the ACR mirror ([gitops#270](https://github.com/spudossity/gitops/pull/270)). Envoy Gateway v1.10.1 does not merge controller defaults into the `EnvoyProxy/gateway` referenced by `Gateway/public`: with `mergeType` unset, this resource replaces those defaults. Without an explicit image, Envoy falls back to Docker Hub, and Gatekeeper's `allowed-repos` policy denies the proxy pod. Keep this digest-pinned image so the proxy passes Gatekeeper.
- `envoyService.name` and `envoyService.labels` are supported by Envoy Gateway v1.10: `KubernetesServiceSpec` has `name` ("When unset, this defaults to an autogenerated name") and `labels` ([Envoy Gateway v1.10 API](https://gateway.envoyproxy.io/docs/api/extension_types/), measured). The fixed name `public-gateway` and label `spudossity.io/ingress-entrypoint: "true"` are what admission pins to.
- `azure-pip-name` names the existing public IP and "is highly recommended to avoid potential throttling". `azure-load-balancer-resource-group` names the resource group that holds it ([AKS static IP](https://learn.microsoft.com/en-us/azure/aks/static-ip), measured).
- `externalTrafficPolicy: Local` keeps the client IP. By default an AKS LoadBalancer Service replaces the client source IP with the node IP; `Local` preserves it ([AKS load balancer](https://learn.microsoft.com/en-us/azure/aks/configure-load-balancer-standard), measured). It is sound here: the Azure LB health-checks each node and sends traffic only to nodes that run a ready Envoy pod, and Envoy reads the client address directly. The cost is uneven spread across the 3 nodes, which does not matter at dev traffic. Envoy Gateway defaults to `Local` anyway (measured, API reference).
- `loadBalancerSourceRanges` is supported on AKS and limits inbound traffic to listed ranges ([AKS load balancer](https://learn.microsoft.com/en-us/azure/aks/configure-load-balancer-standard), measured). Leave it unset: clients come from dynamic residential IPs (`infra/modules/aks/main.tf:32` comment, measured), and Let's Encrypt validation comes from many addresses. It stays available as a lockdown lever if a fixed client range ever exists.
- `azure-dns-label-name` on the Service is not used. The label is set on the IP in OpenTofu, so the name survives Service deletion.

### Envoy proxy deployment mode

Set `EnvoyGateway` `provider.kubernetes.deploy.type: GatewayNamespace` in the add-on's `envoy-gateway-config` ConfigMap (`apps/gateway/base/patches/config-images.yaml`). Envoy Gateway v1.10.1 supports it ([`envoygateway_types.go` L525-L528, L608-L629](https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/envoygateway_types.go#L608-L629), [Gateway Namespace Mode, v1.10](https://gateway.envoyproxy.io/v1.10/tasks/operations/gateway-namespace-mode/), measured). Without it, the default `ControllerNamespace` creates the proxy Deployment and Service in `envoy-gateway-system`, and the LoadBalancer pin to `gateway/public-gateway` would miss. In `GatewayNamespace` mode the internet-exposed proxy pods stay in `gateway`, isolated from the controller's xDS server and the certgen secrets.

The vendored chart does not include the additional permissions this mode needs. Add them in `apps/gateway/base/gateway-namespace-rbac.yaml`, which the base kustomization includes ([`namespaced-infra-manager-rbac.yaml`](https://github.com/envoyproxy/gateway/blob/v1.10.1/charts/gateway-helm/templates/namespaced-infra-manager-rbac.yaml), measured):

- a Role and RoleBinding in namespace `gateway` for ServiceAccount `envoy-gateway-system/envoy-gateway`, with the same rules as the existing `envoy-gateway-gateway-helm-infra-manager` Role;
- a ClusterRole and ClusterRoleBinding for that ServiceAccount allowing only `create` on `tokenreviews` in `authentication.k8s.io`;
- a read-only ClusterRole and ClusterRoleBinding, `envoy-gateway-gateway-namespace-infra-reader`, for that ServiceAccount, allowing only `get`, `list` and `watch` on `serviceaccounts`, `horizontalpodautoscalers` and `poddisruptionbudgets`. In GatewayNamespace mode the controller watches those resources across all namespaces, and it does not become Ready without these reads. Writes stay in the namespaced Role in `gateway`.

## Hostname: one parameter

The public hostname is one value in gitops: `apps/gateway/hostname/hostname.yaml`. The directory has its own `apps/gateway/hostname/kustomization.yaml`, which lists only that file, so other kustomizations can include it without loading a file outside their kustomize load root.

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: ingress-hostname
  namespace: gateway
  annotations:
    config.kubernetes.io/local-config: "true"
data:
  hostname: spudossity-aks-eastus2-01-dev.eastus2.cloudapp.azure.com
```

Both the gateway overlay (`apps/gateway/overlays/aks-eastus2-01/`) and the cert-manager overlay (`apps/cert-manager/overlays/aks-eastus2-01/`) include `apps/gateway/hostname`. With `config.kubernetes.io/local-config: "true"`, the ConfigMap is only a replacements source: kustomize leaves it out of the rendered output, so neither overlay applies or owns a copy. Kustomize `replacements` copy `data.hostname` into:

- `Gateway/public` listener `hostname`. Before exposure the Gateway has only the `http` listener, so the hostname is copied there. After exposure it is copied into both the `http` and `https` listeners. This replacement is in the gateway overlay.
- `Certificate/public-tls` `spec.dnsNames[0]`, in the cert-manager overlay.

**Certificate placement.** `Certificate/public-tls` (`apps/cert-manager/overlays/aks-eastus2-01/certificate-public-tls.yaml`) lives in the cert-manager overlay, in namespace `gateway`, with `argocd.argoproj.io/sync-wave: "2"`, after the `letsencrypt-staging` ClusterIssuer at wave `1`. It sets `issuerRef: {kind: ClusterIssuer, name: letsencrypt-staging}` explicitly ([#256 review](https://github.com/spudossity/gitops/pull/256#pullrequestreview-6584412012), [gitops#244 ruling](https://github.com/spudossity/gitops/issues/244#issuecomment-8284893460)).

App HTTPRoutes set no `spec.hostnames`, so they match the listener hostname. Nothing else names the host. The infra DNS label is the only other place the name appears, and only while the Azure FQDN is in use.

Custom domain later: change `data.hostname` once, and point the custom domain's DNS record at the Azure FQDN or the IP. See Migration to a custom domain.

## Gateway, routes and ownership

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: public
  namespace: gateway
spec:
  gatewayClassName: eg
  infrastructure:
    parametersRef:
      group: gateway.envoyproxy.io
      kind: EnvoyProxy
      name: gateway
  listeners:
    - name: http
      port: 80
      protocol: HTTP
      hostname: <from hostname.yaml>
      allowedRoutes:
        namespaces:
          from: Same
```

This is the pre-exposure Gateway, as shipped by gitops#259 and corrected by gitops#263: only the `http` listener, with `allowedRoutes.namespaces.from: Same`. The `https` listener is not present while the Envoy Service is `ClusterIP`, because it would reference `Secret gateway/public-tls`, and HTTP-01 cannot issue that Secret until the Service is public.

The exposure step (row 6, gitops#246) adds this listener:

```yaml
    - name: https
      port: 443
      protocol: HTTPS
      hostname: <from hostname.yaml>
      tls:
        mode: Terminate
        certificateRefs:
          - name: public-tls
      allowedRoutes:
        namespaces:
          from: Selector
          selector:
            matchExpressions:
              - key: spudossity.io/domain
                operator: In
                values: [agents]
```

Only the platform redirect HTTPRoute and the cert-manager HTTP-01 solver HTTPRoute attach to the `http` listener. After exposure, the `https` listener's selector is on the domain label, as the brief asks. `agents` is the only domain today. A new domain adds its value to `values`. gitops#231 (PR #239) has merged, and the six `*-dev` namespaces are labeled `spudossity.io/domain: agents` (measured, gitops `7098810`), so the selector matches them. gitops#231 is therefore not an open blocker.

**cert-manager and the selector.** Gateway API v1.6.1 `from: Selector` admits only Routes in namespaces matching the selector ([`gateway_types.go` L891-L893](https://github.com/kubernetes-sigs/gateway-api/blob/v1.6.1/apis/v1/gateway_types.go#L891-L893), measured). The `gateway` namespace is **not** labeled with a domain, so a selector on the domain label does not admit routes from `gateway`. cert-manager v1.22.0 creates the HTTP-01 solver's temporary HTTPRoute in the Challenge's namespace, which is the Certificate's namespace, and copies the issuer's `parentRefs` ([`httproute.go` L98, L152](https://github.com/cert-manager/cert-manager/blob/v1.22.0/pkg/issuer/acme/http/httproute.go#L92-L152), measured). The `Certificate` lives in namespace `gateway`, and the issuer points to `Gateway/public` listener `http`, so the solver route and the platform redirect HTTPRoute, both in `gateway`, are admitted by `http` with `from: Same`. App routes attach only to `https`, which keeps the domain selector.

**App HTTPRoute**, owned by the app, in its overlay (for example `workloads/<app>/overlays/aks-eastus2-01/dev/httproute.yaml`):

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: <app>
  labels:
    spudossity.io/expose: "true"
spec:
  parentRefs:
    - name: public
      namespace: gateway
      sectionName: https
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /<app>
      filters:
        - type: URLRewrite
          urlRewrite:
            path:
              type: ReplacePrefixMatch
              replacePrefixMatch: /
      backendRefs:
        - name: <app>
          port: 8080
```

Routing is path-based on the one hostname for now. Host-based routing comes with a custom domain and subdomains, and needs no change to this contract beyond adding `spec.hostnames`.

**Path ownership.** Every rule of an app HTTPRoute must match `PathPrefix: /<app>`, where `<app>` is the workload name from `workloads/<app>/...` and the route's namespace is `<app>-dev`. A rule with no match, `PathPrefix: /`, `Exact: /`, or `RegularExpression`, is rejected. Two routes must not claim prefixes where one is a prefix of the other, including the same prefix twice. The overlap test is a plain string prefix ([gitops#274](https://github.com/spudossity/gitops/pull/274)), with no path-element boundary. So `/orch` and `/orchestrator` overlap, and so do `/orchestrator` and `/orchestrator-v2`. App names must not be string prefixes of each other.

**Backend path.** Use `URLRewrite` `ReplacePrefixMatch: /`, so the backend sees the path with `/<app>` removed ([Gateway API spec, ReplacePrefixMatch](https://gateway-api.sigs.k8s.io/reference/api-spec/main/spec/), measured). Apps keep serving at `/`. The alternative, requiring each app to serve under `/<app>`, would change every exposed app.

**AppProject.** `AppProject/agents` uses a blacklist (`clusters/aks-eastus2-01/platform/projects/agents.yaml:31-37`, measured), so namespaced `HTTPRoute` is already permitted there. Keep the blacklist and add these entries, so only HTTPRoute remains allowed among Gateway API and Envoy Gateway kinds:

```yaml
  namespaceResourceBlacklist:
    - group: gateway.networking.k8s.io
      kind: Gateway
    - group: gateway.networking.k8s.io
      kind: GRPCRoute
    - group: gateway.networking.k8s.io
      kind: TLSRoute
    - group: gateway.networking.k8s.io
      kind: TCPRoute
    - group: gateway.networking.k8s.io
      kind: UDPRoute
    - group: gateway.networking.k8s.io
      kind: ReferenceGrant
    - group: gateway.networking.k8s.io
      kind: BackendTLSPolicy
    - group: gateway.envoyproxy.io
      kind: '*'
```

`Gateway` and `EnvoyProxy` are namespaced, and `agents` destinations are the `*-dev` namespaces, so `clusterResourceWhitelist: []` does not stop a workload Application from creating them. The blacklist does. `GatewayClass` is cluster-scoped and stays blocked by `clusterResourceWhitelist: []`. HTTPRoute stays allowed.

## TLS

**Solver.** cert-manager v1.22.0 is installed (`gitops/apps/cert-manager/base/kustomization.yaml:4`, measured). The Gateway API HTTP-01 solver "creates a temporary HTTPRoute" whose labels or `parentRefs` select a Gateway "that contains a listener on port 80" ([cert-manager HTTP-01](https://cert-manager.io/docs/configuration/acme/http01/), measured). Since cert-manager 1.15 the feature needs `gatewayAPI.enabled: true` in the controller configuration file, and the Gateway API CRDs must exist before cert-manager starts, or cert-manager must be restarted after (same source, measured).

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-staging
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    privateKeySecretRef:
      name: letsencrypt-account
    solvers:
      - http01:
          gatewayHTTPRoute:
            parentRefs:
              - name: public
                namespace: gateway
                kind: Gateway
                sectionName: http
```

The default issuer is Let's Encrypt staging. Production is an explicit switch: a second ClusterIssuer `letsencrypt` with `server: https://acme-v02.api.letsencrypt.org/directory`, selected by the Certificate only after staging succeeds.

**Solver image.** Gatekeeper `allowed-repos` denies any Pod image outside `crspudossity.azurecr.io/` (`gitops/apps/gatekeeper-policies/base/constraints/allowed-repos.yaml`, measured). cert-manager starts solver pods from `quay.io/jetstack/cert-manager-acmesolver:v1.22.0` (`cert-manager.yaml.upstream:13911`, measured), and that image is not in `mirror/images.yaml` (measured). HTTP-01 would fail admission. Mirror the solver image and point `--acme-http01-solver-image` at the mirror, pinned by digest. The manifest digest of `quay.io/jetstack/cert-manager-acmesolver:v1.22.0` is `sha256:8430c859d7af007f7d89dd715a1c8e8cf6fc02e64cda7ca34a91878f5dd77630` (measured from the Quay registry API, `Docker-Content-Digest`, 2027-01-01). Mirror source: `quay.io/jetstack/cert-manager-acmesolver@sha256:8430c859d7af007f7d89dd715a1c8e8cf6fc02e64cda7ca34a91878f5dd77630`. `scripts/mirror-list.py` accepts a digest source. The mirrored target stays a pinned tag, `mirror/quay.io/jetstack/cert-manager-acmesolver:v1.22.0`, because the target must be `mirror/<registry>/<repository>:<pinned-tag>`. The controller arg uses the digest form `crspudossity.azurecr.io/mirror/quay.io/jetstack/cert-manager-acmesolver@sha256:8430c859d7af007f7d89dd715a1c8e8cf6fc02e64cda7ca34a91878f5dd77630`. Import preserves the digest (inferred); confirm the digest in ACR after the mirror runs.

**Port 80.** "The HTTP-01 challenge can only be done on port 80", but Let's Encrypt follows redirects to HTTP or HTTPS on ports 80 or 443 ([Let's Encrypt challenge types](https://letsencrypt.org/docs/challenge-types/), measured). So port 80 must be reachable from the internet, and a redirect to HTTPS is allowed. The platform redirect route matches `PathPrefix: /` on the `http` listener and returns 301 to HTTPS. The solver route matches the exact path `/.well-known/acme-challenge/<token>`. Gateway API gives precedence to an "Exact" path match over a "Prefix" path match ([Gateway API spec](https://gateway-api.sigs.k8s.io/reference/api-spec/main/spec/), measured), so the challenge is served, not redirected. The verification plan tests this live.

**Public Suffix List.** `cloudapp.azure.com` is not on the Public Suffix List. The list has `azure` as a gTLD entry and several Azure suffixes such as `azurewebsites.net`, but no `cloudapp` entry ([Public Suffix List](https://publicsuffix.org/list/public_suffix_list.dat), measured 2027-01-01). Let's Encrypt computes the registered domain with the Public Suffix List ([Let's Encrypt rate limits](https://letsencrypt.org/docs/rate-limits/), measured). So the registered domain for our FQDN is `azure.com`, shared with every other Azure customer that uses an `azure.com` name (inferred). The limit of 50 certificates per registered domain per 7 days is global across all accounts. Hitting it because of other tenants is possible but unlikely to block one hostname (guess). The limit that matters for us is 5 certificates per exact set of identifiers per 7 days (same source, measured).

**Renewal on a weekday-only cluster.** Let's Encrypt certificates last 90 days, and renewal is planned around day 60; lifetimes are moving to 64 and then 45 days ([Let's Encrypt, 2026-02-24](https://letsencrypt.org/2026/02/24/rate-limits-45-day-certs.html), measured). cert-manager renews at 2/3 of lifetime by default (inferred from cert-manager defaults). The longest stop is Friday evening to Monday morning, about 62 hours. A renewal window of weeks covers that. If a renewal falls due while the cluster is stopped, it runs after the next start. Secrets are kept in etcd, and a stopped cluster keeps its state ([AKS stop and start](https://learn.microsoft.com/en-us/azure/aks/start-stop-cluster), measured), so nightly stops do not lose the certificate.

**Rebuild.** The cluster is stateless by rule, but a stop is not a rebuild. If the cluster is deleted and recreated, etcd is gone and the TLS Secret and ACME account key are gone. cert-manager then issues a new certificate for the same identifier. That issuance counts toward the 5-per-7-days duplicate limit, because it is not a renewal of a stored certificate (inferred). Five rebuilds in 7 days would block issuance until the window refills, at 1 per 34 hours (measured, rate limits page). Mitigation: use staging while testing rebuilds. The IP and DNS label are in `rg-infra-dev`, so the hostname stays the same across a cluster rebuild.

## Lockdown

**This is the first inbound internet path into AKS.** Until the exposure step, no Service is reachable from the internet.

1. **Default closed.** The Envoy Service starts as `ClusterIP`. No app has an HTTPRoute. A request that matches no route gets Envoy's default 404.
2. **Explicit opt-in.** An app is exposed only by an HTTPRoute in its own overlay carrying `spudossity.io/expose: "true"`, attached to `gateway/public`, listener `https`. check-gator rejects any other HTTPRoute.
3. **LoadBalancer admission, pinned to one Service.** Do not add `gateway` to `excludedNamespaces`. Today exceptions are whole namespaces only (`gitops/apps/gatekeeper-policies/base/constraints/block-load-balancer.yaml:14-22`, measured), and the template denies every Service with `spec.type: LoadBalancer` with no name match (`general-block-loadbalancer-services.yaml.upstream:22-25`, measured). Extend the `block-load-balancer` template so a LoadBalancer is allowed only when all of these hold:
   - `input.review.object.metadata.namespace == "gateway"`
   - `input.review.object.metadata.name == "public-gateway"`
   - `input.review.object.metadata.labels["spudossity.io/ingress-entrypoint"] == "true"`

   The existing excluded namespaces stay excluded for LoadBalancer only. The Envoy Service is created by the controller at runtime, so this pin is enforced at admission by Gatekeeper, not by a rendered-output CI check. check-gator still checks any Service that is rendered, and checks the rendered `EnvoyProxy`: `envoyService.name` must be `public-gateway` and the label must be set.
4. **NodePort and externalIPs.** Deny `spec.type: NodePort` and any non-empty `spec.externalIPs` on every Service, in every namespace, including the namespaces currently excluded from `block-load-balancer`. Use a new constraint with no `excludedNamespaces`, so the existing LoadBalancer exclusions do not exempt them. check-gator rejects the same two cases in rendered output. No rendered Service in gitops uses NodePort or `externalIPs` today (measured).
5. **Source ranges.** `loadBalancerSourceRanges` stays unset, for the reasons above.
6. **NetworkPolicy, gateway namespace.** Envoy pods accept ingress on TCP 80 and 443 from the internet only. Because the peer allowlist rejects ingress `ipBlock 0.0.0.0/0`, this is a scoped exception keyed to namespace `gateway` and policy name `gateway-internet-ingress`, and only for those two ports. Azure LB health probes for `externalTrafficPolicy: Local` go to the Service's `healthCheckNodePort` on the node, not to the pod port, so the pod policy does not need to admit them (inferred from Kubernetes Local semantics; verify live).
7. **NetworkPolicy, app namespaces.** An exposed app adds an ingress rule from the gateway namespace, peer form (a): `namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: gateway}}`, plus a `podSelector` for the Envoy pods, on the app port. Nothing else changes in the app's default-deny policy.
8. **NetworkPolicy, solver.** During HTTP-01, Envoy connects to the solver pod that cert-manager creates in `gateway`. Allow ingress to solver pods from Envoy pods in the same namespace, form (b), on the solver port.
9. **Envoy egress.** DNS to `kube-system`, and to app pods in namespaces labeled `spudossity.io/domain: agents` on the app port. A domain-label selector is not peer form (a), so it needs the same kind of scoped exception, or it is written as one form (a) peer per app namespace. Prefer one form (a) peer per exposed app namespace, added with the app's opt-in, so no new exception is needed.
10. **xDS connection.** In `GatewayNamespace` mode the proxy in `gateway` connects to the controller Service `envoy-gateway` in `envoy-gateway-system` on TCP `18000` ([`bootstrap.go` L46-L47](https://github.com/envoyproxy/gateway/blob/v1.10.1/internal/xds/bootstrap/bootstrap.go#L46-L47), measured). Allow this egress from `gateway` as peer form (a): `namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}}` and `podSelector: {matchLabels: {control-plane: envoy-gateway}}`, TCP `18000` only. Add a NetworkPolicy in `envoy-gateway-system` selecting those controller pods, allowing ingress on TCP `18000` from form (a) peer `namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: gateway}}` with a `podSelector` for the Envoy proxy pods.

    The proxy sends its projected service account JWT over the same xDS connection, and the controller validates it by creating a TokenReview through the Kubernetes API ([`tokenreview.go` L40-L47](https://github.com/envoyproxy/gateway/blob/v1.10.1/internal/xds/server/kubejwt/tokenreview.go#L40-L47), measured). JWT validation needs no other proxy port. Do not open the controller's other ports (`18001` rate limit, `18002` WASM, `19001` metrics, `9443` webhook) to the proxy.
11. **Security headers.** HSTS is set once at the Gateway, so it is present on the default 404 as well as on routed responses. Envoy Gateway v1.10 `ClientTrafficPolicy` has `spec.headers.lateResponseHeaders`, "settings for global response header modification" ([Envoy Gateway v1.10 API](https://gateway.envoyproxy.io/docs/api/extension_types/), measured). Attach `ClientTrafficPolicy/public-headers` in namespace `gateway` to `Gateway/public` and set `Strict-Transport-Security: max-age=31536000; includeSubDomains` there. Each exposed HTTPRoute still sets the other response headers with the standard `ResponseHeaderModifier` filter: `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`. check-gator requires those three on each exposed route. HSTS, and the check that the Gateway policy sets it, apply only after exposure, when `ClientTrafficPolicy/public-headers` exists.
12. **Default 404.** No catch-all route to any app. Only the platform redirect route exists on port 80.

### check-gator delta

`scripts/check-gator.py` gains three checks. The NetworkPolicy peer check extends the allowlist guard from domain-boundaries (gitops#233). These exceptions are plain NetworkPolicy only; CiliumNetworkPolicy and CiliumClusterwideNetworkPolicy fall under the same CNP/CCNP rules.

```
# A. HTTPRoute opt-in. Render apps/gateway overlays, platform overlays and workloads/*/overlays/<cluster>/<env>.
for route in rendered objects of kind HTTPRoute:
    if route is the platform redirect route in namespace gateway: check it only redirects to https; continue
    FAIL unless route.metadata.labels["spudossity.io/expose"] == "true"
    FAIL unless route lives in a workloads/<app> overlay
    FAIL unless route.spec.parentRefs == [{name: public, namespace: gateway, sectionName: https}]
    FAIL if route.spec.hostnames is set            # hostname comes from the listener only
    FAIL unless some rule filter is ResponseHeaderModifier setting X-Content-Type-Options, X-Frame-Options and Referrer-Policy
    FAIL unless every rule matches PathPrefix /<app>, where <app> is the workload directory name
    FAIL if any rule has no match, PathPrefix /, Exact /, or a RegularExpression path
    FAIL unless every rule has URLRewrite ReplacePrefixMatch /
    # Exception: workload games, namespace games-dev, path /games or /games/, must have NO URLRewrite; FAIL if it has one. See the games design.
    FAIL if the app namespace has no ingress NetworkPolicy peer
         namespaceSelector kubernetes.io/metadata.name == gateway on the app port
# after all routes: FAIL if two app routes have PathPrefix values where one is a string prefix of the other (plain string prefix, so /orchestrator and /orchestrator-v2 overlap)
# After exposure, ClientTrafficPolicy/public-headers must set Strict-Transport-Security. Before exposure that policy is absent.

# B. NetworkPolicy exceptions, scoped.
internet_ingress_exception = (namespace == "gateway", policy == "gateway-internet-ingress")
# allowed only if every ingress rule has ports exactly {TCP 80, TCP 443}
# and every peer is ipBlock 0.0.0.0/0 with no except. Any other policy or namespace: unchanged allowlist.

# C. Externally exposed Services.
for svc in rendered Services:
    FAIL if svc.spec.type == "NodePort"
    FAIL if svc.spec.externalIPs is non-empty
    if svc.spec.type == "LoadBalancer":
        FAIL unless svc.metadata.namespace == "gateway" and svc.metadata.name == "public-gateway"
for ep in rendered EnvoyProxy:
    FAIL unless ep.spec.provider.kubernetes.envoyService.name == "public-gateway"
    FAIL unless ep.spec.provider.kubernetes.envoyService.labels["spudossity.io/ingress-entrypoint"] == "true"
# Runtime pin is Gatekeeper admission, because the controller creates the Service.
```

Tests (fixtures under the existing check-gator negative-test step, `gitops/.github/workflows/ci.yml:192`):

| # | Fixture | Expected |
| --- | --- | --- |
| 1 | HTTPRoute without `spudossity.io/expose` | fail |
| 2 | HTTPRoute with `spudossity.io/expose: "false"` | fail |
| 3 | HTTPRoute with parentRef to another Gateway or namespace | fail |
| 4 | HTTPRoute attached to `sectionName: http` | fail |
| 5 | HTTPRoute with `spec.hostnames` set | fail |
| 6 | HTTPRoute missing one of X-Content-Type-Options, X-Frame-Options, Referrer-Policy | fail |
| 7 | Opted-in HTTPRoute whose app namespace lacks ingress from `gateway` | fail |
| 8 | Valid opted-in HTTPRoute with `PathPrefix: /<app>`, prefix rewrite, headers and app ingress from `gateway` | pass |
| 9 | `gateway/gateway-internet-ingress` with `0.0.0.0/0` on TCP 80 and 443 | pass |
| 10 | Same policy with port 8080 added | fail |
| 11 | Ingress `0.0.0.0/0` in policy `gateway-internet-ingress` in another namespace | fail |
| 12 | Ingress `0.0.0.0/0` in namespace `gateway` under another policy name | fail |
| 13 | LoadBalancer Service in a workload namespace | fail |
| 14 | Platform redirect route on `http` with 301 to https | pass |
| 15 | Second LoadBalancer Service in `gateway` with another name | fail |
| 16 | LoadBalancer `gateway/public-gateway` with label `spudossity.io/ingress-entrypoint: "true"` | pass |
| 17 | LoadBalancer `gateway/public-gateway` without that label | fail |
| 18 | NodePort Service in a workload namespace | fail |
| 19 | NodePort Service in `kube-system` | fail |
| 20 | Service with `externalIPs` set | fail |
| 21 | HTTPRoute with `PathPrefix: /` | fail |
| 22 | HTTPRoute rule with no matches | fail |
| 23 | HTTPRoute with a `RegularExpression` path | fail |
| 24 | HTTPRoute whose `PathPrefix` is another app's name | fail |
| 25 | Two HTTPRoutes with overlapping prefixes, `/orch` and `/orchestrator` | fail |
| 25b | Two HTTPRoutes with prefixes `/orchestrator` and `/orchestrator-v2` (plain string prefix) | fail |
| 26 | HTTPRoute missing `URLRewrite ReplacePrefixMatch: /` | fail |
| 27 | After exposure (row 6): `ClientTrafficPolicy/public-headers` missing HSTS | fail |
| 28 | After exposure (row 6): rendered `Gateway/public`: `http` listener `from: Same`, `https` listener `from: Selector` with `spudossity.io/domain` `In` `[agents]`. Before exposure, the rendered Gateway has only the `http` listener, `from: Same` | pass |
| 29 | Row 6: rendered gateway and cert-manager overlays with `GatewayNamespace` and the `gateway` RBAC, including the read-only cluster reader; no hostname ConfigMap in either | pass |

Gatekeeper admission tests, as gator suites under `tests/gatekeeper/` like `block-persistent-disks-suite.yaml`:

| Suite case | Object | Expected |
| --- | --- | --- |
| allow-public-gateway | LoadBalancer `gateway/public-gateway` with the entrypoint label | no violation |
| deny-other-lb-in-gateway | LoadBalancer in `gateway` with another name | violation |
| deny-public-gateway-without-label | LoadBalancer `gateway/public-gateway` without the label | violation |
| deny-nodeport | NodePort Service in a workload namespace | violation |
| deny-nodeport-excluded-namespace | NodePort Service in `kube-system` | violation |
| deny-externalips | Service with `externalIPs` | violation |

Path overlap is checked only by check-gator. Gatekeeper admission sees one object at a time, and a referential constraint would need a data sync, so overlap across routes is not practical there. The per-route path rules are also left to check-gator, which already renders every route.

## Cost

Prices: Azure retail, `eastus2`, 2027-01-01 (measured). Standard static IPv4 is $0.005/hour ([Azure IP pricing](https://azure.microsoft.com/en-us/pricing/details/ip-addresses/), [Retail Prices API](https://prices.azure.com/api/retail/prices)). Standard Load Balancer: first 5 rules $0.025/hour, additional rules $0.01/rule/hour, and no hourly charge when no rules are configured ([Azure Load Balancer pricing](https://azure.microsoft.com/en-us/pricing/details/load-balancer/), measured).

| Item | Rate | Hours/month | Monthly |
| --- | --- | --- | --- |
| Static Standard IP `pip-aks-infra-dev-ingress` | $0.005/hour | 730 | 0.005 × 730 = **$3.65** |
| Standard LB rules for ports 80 and 443 | $0 incremental | 730 | **$0** |
| Envoy Gateway pods | node compute already paid | run only while AKS runs | **$0** |
| Let's Encrypt certificate | free | | **$0** |
| **Total** | | | **about $3.65** |

**LB rule charge.** `outbound_type` is not set in `infra/modules/aks/main.tf`, and `load_balancer_profile.outbound_ip_address_ids` points at the outbound IP (`main.tf:79-81`, measured). The default outbound type is `LoadBalancer` ([AKS Standard Load Balancer](https://learn.microsoft.com/en-us/azure/aks/load-balancer-standard), measured). So the cluster already uses the Standard LB for outbound and already pays for the first-5-rules tier. There is no NAT gateway. The new Service adds inbound rules on the same LB. As long as the LB's total load-balancing and outbound rules stay at 5 or fewer, the added rules cost nothing. If they went past 5, each extra rule is $0.01 × 730 = $7.30/month. The roughly $18/month case (0.025 × 730 = $18.25) would apply only if the LB had no rules before, which is not this cluster. Rule count is inferred from the config; confirm with `az network lb rule list` on the node RG LB after exposure.

**Stopped cluster.** AKS stop deallocates the control plane and nodes and keeps cluster state ([AKS stop and start](https://learn.microsoft.com/en-us/azure/aks/start-stop-cluster), measured). The static IP is billed "irrespective of the associated resource" ([Azure IP pricing](https://azure.microsoft.com/en-us/pricing/details/ip-addresses/), measured), so it bills 24/7, nights and weekends included. That is already in the 730 hours. The IP address and DNS label stay the same. The Envoy pods stop with the nodes, so the hostname does not answer while AKS is stopped. Whether LB rule charges continue while the cluster is stopped is not stated in the sources (guess: yes, rules stay configured). At most that is inside the tier already paid.

## Migration to AGC later

Only the front door and GatewayClass change. HTTPRoutes stay.

Changes:

1. infra: AGC traffic controller, frontend and association, plus the delegated subnet. Remove the LB Service exposure.
2. gitops: install the ALB Controller as a platform add-on with its workload identity.
3. gitops: Gateway `spec.gatewayClassName` changes from `eg` to the AGC class. Listener shape stays HTTP 80 and HTTPS 443.
4. gitops: remove `EnvoyProxy/gateway`, the Envoy Gateway controller and its CRDs.
5. gitops: cert-manager issuer `parentRefs` point at the same Gateway name, so no change if the Gateway name stays `public`.
6. DNS: the hostname changes from the Azure cloudapp FQDN to the AGC frontend FQDN, unless a custom domain is in place. With a custom domain, only the DNS record target changes.
7. NetworkPolicy: the app ingress peer changes from namespace `gateway` to wherever AGC traffic enters, if that differs.

Unchanged: every app HTTPRoute, the opt-in label, the check-gator HTTPRoute rules, the hostname parameter file.

## Migration to a custom domain

1. Justin buys the domain (later, Justin-only).
2. Create a DNS record for the chosen hostname pointing at `spudossity-aks-eastus2-01-dev.eastus2.cloudapp.azure.com` (CNAME) or the static IP (A).
3. Change `apps/gateway/hostname/hostname.yaml` `data.hostname` to the custom hostname. Replacements update the listeners and the Certificate. cert-manager issues a new certificate for the new name.
4. Keep the Azure FQDN until the new certificate is Ready, then remove it. Both can be served during the switch only if a second listener hostname is added; not needed for dev.

## Rollout and rollback

Rollout order is the sub-issue order below. The Service stays `ClusterIP` until the last gitops step, so nothing is public before TLS, policies and checks are in place.

Rollback, fastest first:

1. **Close the door:** set `EnvoyProxy` `envoyService.type: ClusterIP` in gitops and let Argo CD sync. The LB inbound rules and frontend for the Service are removed. The IP stays allocated, with its DNS label. Then check that no Azure LB rule or frontend for this Service remains.
2. **Remove exposure entirely:** revert the exposure PR. Same result through GitOps.
3. **Remove one app:** delete its HTTPRoute or its opt-in label.
4. **Full removal:** revert the gateway add-on PRs, then destroy the `ingress-ip` unit if the IP is no longer wanted. Keeping the IP keeps the hostname for a later retry.

Do not delete the Service by hand; Argo CD self-heal recreates it.

## Failure model

| Failure | Effect | Handling |
| --- | --- | --- |
| DNS label taken in eastus2 | infra apply fails | pick another label, update `hostname.yaml` |
| Cluster identity lacks rights on the IP | Service stays pending | role assignment in the `ingress-ip` unit |
| HTTP-01 fails | Certificate not Ready, HTTPS serves no valid cert | check port 80 path, solver image admission, solver HTTPRoute accepted |
| Duplicate certificate limit hit | issuance refused for up to 7 days | use staging during rebuild tests |
| Envoy pod down | endpoint down; with `Local`, only nodes with a ready pod receive traffic | restart; 1 replica is acceptable for dev |
| Cluster stopped | hostname does not answer | expected |

## Security and identity

- The cluster control plane identity gets `Network Contributor` on the ingress IP only.
- No new secrets. The ACME account key and TLS key are Secrets in the cluster, recreated on rebuild.
- Internet traffic terminates TLS at Envoy. Traffic from Envoy to apps stays in-cluster and is limited by NetworkPolicy.
- Gateway API CRDs and Envoy Gateway CRDs are vendored and pinned.

## Observability

- Envoy access logs to stdout, collected by the existing OTel collector if it tails pod logs (inferred; confirm in implementation).
- Alert when `Certificate/public-tls` is not Ready for more than 1 hour while the cluster runs.
- Alert when the Gateway is not `Programmed`.

## Verification plan

Before exposure (Service is ClusterIP):

- `kubectl -n gateway get gateway public`: `Accepted=True`, `Programmed=True`.
- `kubectl -n gateway get deployment,service`: the Envoy proxy Deployment and Service `public-gateway` are in `gateway`, and `envoy-gateway-system` has no Envoy proxy Deployment or Service. The controller creates both at runtime, so kustomize output cannot show them directly. Leftover ControllerNamespace-mode objects in `envoy-gateway-system` are removed by the PostSync hook `Job/prune-stale-controller-ns-proxy`. It deletes only four named objects there: Deployment, ServiceAccount and ConfigMap `envoy-gateway-public-1e7f3513`, and Service `public-gateway`. Its Role in `envoy-gateway-system` grants only `delete`, limited by `resourceNames` to those names.
- From a pod in the cluster: `curl -H "Host: <hostname>" http://<envoy-clusterip>/.well-known/...` reaches the solver path; other paths on port 80 return 301 to https.
- `kubectl -n gateway get certificate public-tls`: the Certificate exists. It is not Ready before exposure, and that is expected, because HTTP-01 cannot reach the ClusterIP Service from the internet.
- CI: check-gator tests 1-26 and the Gatekeeper suite cases above. Tests 27-29 apply after exposure.

After exposure:

- `curl -I https://<hostname>/` returns 404 with `Strict-Transport-Security` from the Gateway `ClientTrafficPolicy`, and a valid certificate for the hostname. The other security headers are checked on an opted-in route response, because they are set per HTTPRoute.
- `curl -I http://<hostname>/` returns 301 to https.
- `kubectl -n gateway get svc`: EXTERNAL-IP equals the static IP.
- An app without opt-in is not reachable. An opted-in test route, if used, is reachable only through its path.
- From an app pod, confirm traffic from other namespaces is still denied.

## Sub-issue split

One repo per sub-issue. Each is sized for a 15-minute Claude session. Lead Engineer opens them under the parent.

| # | Repo | Title | File pointers | Acceptance (CI) | Blocked by |
| --- | --- | --- | --- | --- | --- |
| 1 | infra | Static ingress public IP, DNS label, role assignment | new `live/dev/ingress-ip/terragrunt.hcl`, reuse pattern `modules/aks/main.tf:1-31` | `tofu-verify` passes; plan shows Standard static IP in `rg-infra-dev`, `domain_name_label`, Network Contributor for `id-aks-infra-dev` on that IP | parent |
| 2 | gitops | Gateway API standard CRDs and Envoy Gateway v1.10.1 add-on, images mirrored; blacklist Gateway API kinds in `agents` | new `apps/gateway/` (controller part), `mirror/images.yaml`, `clusters/aks-eastus2-01/platform/apps/`, `platform/projects/platform.yaml` destinations `envoy-gateway-system`, `gateway`, and `GatewayClass` in the cluster whitelist, `platform/projects/agents.yaml` | kustomize renders; image mirror check passes; gator passes; no Gateway yet; `agents` blacklists Gateway, GRPCRoute, TLSRoute, TCPRoute, UDPRoute, ReferenceGrant, BackendTLSPolicy and `gateway.envoyproxy.io/*`, and still allows HTTPRoute | parent |
| 3 | gitops | cert-manager Gateway API solver, solver image mirrored and pinned by digest, staging ClusterIssuer by default | `apps/cert-manager/base/patches/`, new config ConfigMap, `mirror/images.yaml`, `platform/projects/platform.yaml` `ClusterIssuer` whitelist | render shows `gatewayAPI.enabled: true`, solver image from the ACR mirror pinned by digest, and default ClusterIssuer `letsencrypt-staging`; CRDs sync before cert-manager (wave) | 2 |
| 4 | gitops | Gateway, EnvoyProxy (ClusterIP, name `public-gateway`), `GatewayNamespace` deploy mode, hostname parameter, redirect route, Certificate. As shipped by gitops#259 and gitops#263, the pre-exposure Gateway is HTTP-only | `apps/gateway/hostname/hostname.yaml`, `apps/gateway/hostname/kustomization.yaml`, `apps/gateway/overlays/aks-eastus2-01/`, `apps/gateway/base/patches/config-images.yaml`, `apps/cert-manager/overlays/aks-eastus2-01/` | render shows hostname replaced into the `http` listener and the Certificate; no hostname ConfigMap rendered; `EnvoyGateway` `provider.kubernetes.deploy.type: GatewayNamespace` with RBAC in `apps/gateway/base/gateway-namespace-rbac.yaml` to create the proxy Deployment and Service `public-gateway` in `gateway`, plus the read-only cluster reader, verified live there; the Gateway has only the `http` listener, `from: Same`; Certificate in the cert-manager overlay at wave 2, namespace `gateway`, `issuerRef` `letsencrypt-staging`, and not Ready before exposure; Service type ClusterIP; EnvoyProxy sets name `public-gateway` and label `spudossity.io/ingress-entrypoint`; no HSTS ClientTrafficPolicy; replacements fail if hostname file missing. Sync waves: CRDs, `Namespace/gateway` and the RBAC in `apps/gateway/base/gateway-namespace-rbac.yaml` (Role and RoleBinding `envoy-gateway-gateway-namespace-infra-manager`, ClusterRole and ClusterRoleBinding `envoy-gateway-gateway-namespace-tokenreview`, ClusterRole and ClusterRoleBinding `envoy-gateway-gateway-namespace-infra-reader`) at wave 0, controller `Deployment/envoy-gateway` at wave 1, and `GatewayClass/eg`, `EnvoyProxy/gateway`, `Gateway/public` and `HTTPRoute/https-redirect` at wave 2 | 1, 3 |
| 5 | gitops | NetworkPolicy for gateway (including xDS TCP 18000 to `envoy-gateway-system`), LoadBalancer pin to `gateway/public-gateway`, NodePort and externalIPs denial, check-gator HTTPRoute, path, exception and Service checks | `apps/gateway/`, `apps/gatekeeper-policies/base/constraints/block-load-balancer.yaml`, the block-load-balancer template, new NodePort/externalIPs constraint and suite, `scripts/check-gator.py` | tests 1-26 and the Gatekeeper suite cases pass; tests 27-29 move to row 6; render shows `gateway` egress and `envoy-gateway-system` ingress for xDS TCP 18000 | 4, gitops#233 |
| 6 | gitops | Expose: Envoy Service `type: LoadBalancer` on the static IP, and add the `https` listener, `public-tls`, the `agents` selector, and HSTS | `apps/gateway/overlays/aks-eastus2-01/` | render shows LoadBalancer, `azure-pip-name`, `azure-load-balancer-resource-group`, `externalTrafficPolicy: Local`; check C passes; the `https` listener references `public-tls` and selects `agents`; `ClientTrafficPolicy/public-headers` sets HSTS; tests 27, 28 and 29 pass | 5, 1 applied |
| 7 | docs | Document ingress in the architecture overview | `architecture/overview.md` | docs CI passes | 6 |

`AppProject/agents` keeps HTTPRoute allowed and blacklists the other Gateway API kinds and `gateway.envoyproxy.io/*`, in sub-issue 2. No app opt-in is part of this feature. gitops#231 is merged, so it is not a blocker.

## Justin's steps

- None required to land the design or the Azure FQDN path, as far as the repo shows. The `ingress-ip` unit creates the role assignment through the infra pipeline. If the pipeline identity cannot create role assignments, Justin grants `Network Contributor` on `pip-aks-infra-dev-ingress` to `id-aks-infra-dev` (conditional).
- No provider registration is expected: `Microsoft.Network` is already used by the outbound public IP (inferred).
- Later: buy a domain, then do the custom domain migration.

## Open questions

- Exact Standard LB rule count on the node RG load balancer after exposure. Confirm with `az network lb rule list`.
- Whether health probes need any NetworkPolicy allowance under Cilium with `Local`. Verify live before exposure.
- DDoS: v1 has no WAF and no DDoS policy beyond Azure's platform default. Decide later whether that is enough.
- Access logs: Envoy access logs are inferred to reach stdout. Confirm collection in implementation.
- Rollback check: confirm after rollback that no Azure LB rule or frontend for the gateway Service remains.

## Addendum (2027-01-01)

[docs#70](https://github.com/spudossity/docs/issues/70). The text above is corrected in place.

1. **Listener routes.** The `http` listener now uses `from: Same`; `https` keeps the `agents` selector. The previous example applied the selector to both, which blocked the redirect and the ACME solver in `gateway` ([gitops#259 finding](https://github.com/spudossity/gitops/pull/259#issuecomment-8285679276)).
2. **Hostname and Certificate.** The hostname file is `apps/gateway/hostname/hostname.yaml`, a local-config ConfigMap shared by both overlays, and the Certificate is in the cert-manager overlay at wave 2 ([gitops#259 review](https://github.com/spudossity/gitops/pull/259#pullrequestreview-6584648341), [gitops#244 ruling](https://github.com/spudossity/gitops/issues/244#issuecomment-8284893460)).
3. **Proxy deployment mode.** Envoy Gateway uses `GatewayNamespace`, so the proxy Deployment and Service are created in `gateway`, with the RBAC and xDS network rules that mode needs ([Envoy Gateway v1.10 docs](https://gateway.envoyproxy.io/v1.10/tasks/operations/gateway-namespace-mode/)).

## Addendum (2027-01-01): pre-exposure sync deadlock

gitops#259 merged as `b016313`. The `gateway` Application then stayed OutOfSync (gitops#260). gitops#263, merged as `cefa48f`, fixed the deadlock. Three causes combined:

1. **Sync-wave inversion.** `Gateway/public`, `GatewayClass/eg`, `EnvoyProxy/gateway` and `HTTPRoute/https-redirect` were at wave 0, while `Deployment/envoy-gateway` was at wave 1. Argo CD waits for a wave to become Healthy before starting the next wave, so the Gateway blocked the controller rollout it needed.
2. **Missing cluster read RBAC.** In GatewayNamespace mode the controller watches ServiceAccounts, HorizontalPodAutoscalers and PodDisruptionBudgets across all namespaces. The vendored ClusterRole did not grant those reads, so the controller could not become Ready. The fix adds the read-only ClusterRole in `apps/gateway/base/gateway-namespace-rbac.yaml`.
3. **HTTPS listener referencing a certificate that cannot be issued while the Service is ClusterIP.** The `https` listener referenced `Secret gateway/public-tls`. HTTP-01 cannot issue that Secret before exposure. Argo CD marks a Gateway listener with `ResolvedRefs=False` as Degraded.

gitops#263 makes the pre-exposure Gateway HTTP-only, moves the Gateway resources to wave 2, adds the read-only cluster RBAC, and adds the PostSync cleanup hook for the leftover controller-namespace proxy objects. The `https` listener, `public-tls` reference, `agents` selector and HSTS move to the exposure step, gitops#246.

## Addendum (2027-01-01): games route exception

[docs#74](https://github.com/spudossity/docs/issues/74). Cross-reference for the [games design](games.md#3-route); the text above is otherwise unchanged.

1. **No-rewrite exception.** The games PWA is served at `/games/` with no `URLRewrite`, so `check-gator.py` makes one exception to the rewrite rule: workload `games`, namespace `games-dev`, path `/games` or `/games/`. A games route that has a rewrite is rejected, and every other app still needs `ReplacePrefixMatch: /`. All other route checks still apply.
2. **`https` listener selector.** The `spudossity.io/domain` selector becomes `In` `[agents, games]`, so the Gateway example and row 28 read `[agents, games]`. The `http` listener stays `from: Same`. See [domain-boundaries](domain-boundaries.md#addendum-2027-01-01-games-domain).
3. **Overlap is a plain string prefix.** Corrected in the path ownership paragraph and the check-gator delta above ([gitops#274](https://github.com/spudossity/gitops/pull/274)). `/games/` and `/games` are one claim for this purpose.
