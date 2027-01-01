# ADR 0004: In-cluster Gateway API Ingress on a Static Public IP

- **Status:** Proposed
- **Date:** 2027-01-01
- **Parent Feature issue:** [spudossity/.github#65](https://github.com/spudossity/.github/issues/65)

## Context

AKS has no inbound internet path. All Services are ClusterIP, and Gatekeeper `block-load-balancer` denies `LoadBalancer` Services (`spudossity/gitops` `apps/gatekeeper-policies/base/constraints/block-load-balancer.yaml`, measured). Justin chose the roughly $4/month in-cluster option for ingress. Earlier options, Cloudflare Tunnel and Azure Application Gateway for Containers, are dropped.

## Options

1. **Envoy Gateway** in the cluster, behind a `LoadBalancer` Service on a static Standard public IP.
2. **NGINX Gateway Fabric**, same front door.
3. **Cilium Gateway API**, built into the CNI.

## Decision

Choose option 1, with the front door described above. Details are in the [ingress design](../designs/ingress.md).

- Envoy Gateway v1.10.1 and NGINX Gateway Fabric v2.9.2 both pass Gateway API conformance core and extended for HTTP (measured, [Gateway API conformance reports](https://github.com/kubernetes-sigs/gateway-api/tree/main/conformance/reports)). Both are stateless. Envoy Gateway is picked because its Service settings, including `ClusterIP` for rollback, live on one `EnvoyProxy` resource in git, and its control plane ships with resource requests.
- Cilium Gateway API is skipped. Cilium requires `kubeProxyReplacement=true` for it ([Cilium docs](https://docs.cilium.io/en/stable/network/servicemesh/gateway-api/gateway-api/), measured), and AKS does not document support for enabling it on its managed Cilium (inferred).
- No ingress-nginx.

Cost (measured, Azure retail, eastus2): one static Standard IP at $0.005/hour × 730 = $3.65/month. The Standard LB already has outbound rules because `outbound_type` is unset and defaults to `LoadBalancer`, so inbound rules within the first 5 add $0 (rule count inferred).

## Consequences

- This opens the first inbound internet path to AKS. Exposure is off by default; each app opts in with an HTTPRoute label checked by CI.
- **Amends ADR 0002.** [ADR 0002](0002-compute-aks-argocd.md) line 45 records `ClusterIP`-only access, with no extra ingress LoadBalancer or public IP, as a cost tradeoff. This ADR changes that one point on purpose: AKS gets one inbound path, a `LoadBalancer` Service on one static public IP, pinned to `gateway/public-gateway`. Everything else in ADR 0002 stays: AKS Free tier, Argo CD, and the weekday stop/start schedule. ADR 0002 is not superseded.
- The static IP bills 24/7, including while AKS is stopped. The gateway pods stop with AKS.
- The hostname is the Azure DNS label `<label>.eastus2.cloudapp.azure.com` until Justin buys a domain. The hostname is one gitops value.
- TLS uses Let's Encrypt HTTP-01. A cluster rebuild loses the TLS Secret and reissues, which counts toward the duplicate certificate limit.
- A later move to AGC changes the GatewayClass and front door only. HTTPRoutes stay.
