# Design: Agent chat UI

- **Status:** Draft
- **Parent Feature issue:** [spudossity/.github#70](https://github.com/spudossity/.github/issues/70)
- **Conformance sign-off:** pending

## Context

Open WebUI in front of the agent framework, signed in with Google, usable on a phone and a laptop. Hard constraints from #70: only `spudoss@gmail.com` after QA. Justin's 7:34 AM CT update lets QA use one test Google account until QA passes; emptyDir now, persistent later with one change; a second hostname only on a second Azure static IP with its own `cloudapp.azure.com` label; no Microsoft/Entra login; the cluster runs on weekdays and is stateless.

Inspected: docs `b9dc5d7`, gitops `bc59c0a`, infra `035ac90`, agent-framework `58faed4`.

Today the framework has no OpenAI-style HTTP API. `MapAgentA2A` in `src/AgentSdk/A2A/A2AServer.cs` serves `POST /a2a` (`tasks/send`, `tasks/get`, `tasks/cancel`), the agent card, `/healthz` and `/readyz`. `TemporalTaskBackend.WorkflowIdFor` builds `agent:{agentName}:{taskId}`, and `taskId` is a GUID. Sessions are `SessionKey(agentName, userId, sessionId)` in `src/AgentSdk/Sessions`, stored in memory (`AddInMemorySessionStore`). Each id must match `[A-Za-z0-9._-]{1,128}`. Model calls go to Microsoft Foundry from `src/AgentSdk/Model/FoundryModelClient.cs`. The orchestrator and specialist both host this server.

## Hostname

Open WebUI does not support a subpath. Its reverse-proxy requirements say: "Serve from the root of a hostname. The frontend requests `/api/...`, `/ws/socket.io` and `/_app/...` from the domain root and there is no base-path setting." ([requirements](https://docs.openwebui.com/getting-started/advanced-topics/https/requirements)). The subpath pull request was closed by the maintainer as "Not wanted, will not be supported" ([open-webui#23242](https://github.com/open-webui/open-webui/pull/23242)). So it needs its own hostname.

Use a second Gateway, `gateway/agents`, not a second listener on `public`. Envoy Gateway gives each Gateway its own Envoy proxy Deployment and Service, and the Service settings, including the Azure IP annotation, live on the `EnvoyProxy` that one Gateway references (`apps/gateway/overlays/aks-eastus2-01/gateway.yaml`). A second listener on `public` would share `public-gateway` and its one IP.

- Infra: reuse `modules/ingress-ip` in a new unit `live/dev/agents-ip`. Name `pip-aks-infra-dev-agents`, DNS label `spudossity-aks-eastus2-01-agents`, so the host is `spudossity-aks-eastus2-01-agents.eastus2.cloudapp.azure.com`.
- `EnvoyProxy/agents`: Service name `agents-gateway`, label `spudossity.io/ingress-entrypoint: "true"`, `externalTrafficPolicy: Local`, annotations `service.beta.kubernetes.io/azure-pip-name: pip-aks-infra-dev-agents` and `azure-load-balancer-resource-group: rg-infra-dev`. Same pinned Envoy image and resources as `EnvoyProxy/gateway`.
- Listeners `http` 80 and `https` 443, hostname from a new ConfigMap `apps/gateway/hostname/agents-hostname.yaml`. HTTP redirects to HTTPS. `Certificate/agents-tls` in `gateway`, issuer `letsencrypt` (production HTTP-01). The existing issuer's solver `parentRefs` names `public`, so add a second ClusterIssuer `letsencrypt-agents` whose solver attaches to `agents` listener `http`. Both listeners admit routes from namespaces labeled `spudossity.io/domain: agents`; the `http` listener also admits `gateway` for the redirect and solver.
- Cost: one Standard static IPv4 is $0.005/hour in eastus2, $3.65 per 730 hours, billed while the cluster is stopped ([Azure retail prices](https://prices.azure.com/api/retail/prices?$filter=serviceName%20eq%20'Virtual%20Network'%20and%20armRegionName%20eq%20'eastus2'%20and%20contains(meterName,'IP')), [pricing page](https://azure.microsoft.com/en-us/pricing/details/ip-addresses/)). Load-balancer rule charges stay $0 only while the LB has at most 5 rules; the current rule count is inferred, not measured.

Gatekeeper and CI currently pin the only LoadBalancer to `gateway/public-gateway` with `pip-aks-infra-dev-ingress` (`apps/gatekeeper-policies/base/upstream/general-block-loadbalancer-services.yaml.upstream`, `scripts/check-gator.py`). `check-gator.py` also requires every exposed HTTPRoute to target `gateway/public` listener `https`, to set no `spec.hostnames`, and to use `PathPrefix /<app>`. The gitops gateway row extends those pins to exactly one more Service, `gateway/agents-gateway` with `pip-aks-infra-dev-agents`, and allows the agents-chat route on `gateway/agents` with `PathPrefix /`. No other LoadBalancer or root path is allowed.

## Authentication

Envoy Gateway `SecurityPolicy` in namespace `gateway`, targeting Gateway `agents`. The policy stays in `gateway` with its client secret, and it covers the one route on that Gateway.

OIDC: issuer `https://accounts.google.com`, scopes `openid` and `email`. The default redirect URL is `%REQ(x-forwarded-proto)%://%REQ(:authority)%/oauth2/callback` ([v1.10.1 `oidc_types.go`](https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/oidc_types.go)), so Justin registers `https://spudossity-aks-eastus2-01-agents.eastus2.cloudapp.azure.com/oauth2/callback` and origin `https://spudossity-aks-eastus2-01-agents.eastus2.cloudapp.azure.com`. Pin `cookieNames.suffix: agents-chat`, so the ID token cookie is `IdToken-agents-chat`. Set cookie `SameSite: Lax`.

Authorization can use that ID token. A maintainer showed OIDC plus a JWT provider that reads the ID-token cookie, plus `authorization` on claims ([envoyproxy/gateway#4140](https://github.com/envoyproxy/gateway/issues/4140)). [JWT claim authorization, v1.10](https://gateway.envoyproxy.io/v1.10/tasks/security/jwt-claim-authorization/) documents `defaultAction: Deny` and claim matches. No oauth2-proxy.

```yaml
jwt:
  providers:
    - name: google-id
      issuer: https://accounts.google.com
      remoteJWKS:
        uri: https://www.googleapis.com/oauth2/v3/certs
      extractFrom:
        cookies: [IdToken-agents-chat]
      claimToHeaders:
        - claim: email
          header: X-Auth-Request-Email
authorization:
  defaultAction: Deny
  rules:
    - name: allow-justin
      action: Allow
      principal:
        jwt:
          provider: google-id
          claims:
            - name: email
              values: ["spudoss@gmail.com", "spudossity@gmail.com"]
            - name: email_verified
              values: ["true"]
```

Envoy says a `claim_to_headers` header "is only reserved for jwt claim; any other value will be overwritten" ([jwt_authn config](https://www.envoyproxy.io/docs/envoy/latest/api-v3/extensions/filters/http/jwt_authn/v3/config.proto)). A client-supplied `X-Auth-Request-Email` is therefore replaced by the verified claim. Also remove client-supplied `X-Forwarded-Email`, `X-OpenWebUI-User-Email`, `X-OpenWebUI-User-Id`, `X-OpenWebUI-User-Name`, `X-OpenWebUI-User-Role` and `X-OpenWebUI-Chat-Id` on this route with an HTTPRoute `RequestHeaderModifier`, so a browser cannot inject them. Open WebUI sets the `X-OpenWebUI-*` headers itself on its own upstream calls.

### Allowlist

The allowlist is one gitops value: the file `apps/gateway/agents-chat/allowlist.yaml`, key `emails`, a comma-separated list. Until QA passes it is `spudoss@gmail.com,spudossity@gmail.com`. Kustomize replacements cannot split a comma-separated value into a YAML list, and the orchestrator overlay cannot read a file outside its kustomize root. So row 3 copies the same list into the SecurityPolicy email claim `values` and into `AGENT_CHAT_ALLOWED_EMAILS` on the orchestrator, and a CI test fails if either differs from `apps/gateway/agents-chat/allowlist.yaml`. One source of truth, checked rather than generated. Justin supplies the QA email and adds that same account as a test user on the Google OAuth consent screen. If the consent screen is in Testing, Google itself refuses accounts that are not test users; the SecurityPolicy is still the allowlist.

After QA passes, a follow-up gitops PR changes that one value to `spudoss@gmail.com`. Justin removes `spudossity@gmail.com` from the Google test users.

Google's `email_verified` is a boolean. If Envoy compares claim values only as strings and does not match `true`, the rule denies everyone, which fails closed. The gateway row checks this on the cluster. If it does not match, stop and report; do not drop the `email_verified` check.

Open WebUI ([environment reference](https://github.com/open-webui/docs/blob/main/docs/reference/env-configuration.mdx)):

- `WEBUI_AUTH_TRUSTED_EMAIL_HEADER=X-Auth-Request-Email`. Trusted-header sign-in creates the account on first request.
- `DEFAULT_USER_ROLE=user`. Both allowed accounts are ordinary users, so the QA account cannot use admin chat access. The gateway, not this role, is the allowlist.
- `ENABLE_LOGIN_FORM=false` hides the password form and refuses local sign-up.
- `ENABLE_SIGNUP=false` is not set, because trusted-header account creation needs signup. The gateway already limits who reaches the pod.
- `WEBUI_AUTH=true` (default).
- `WEBUI_SESSION_COOKIE_SECURE=true` and `WEBUI_AUTH_COOKIE_SECURE=true`. SameSite stays `lax`, the default.
- `ENABLE_PERSISTENT_CONFIG=false`, so the environment is the configuration and nothing depends on clicking in the UI.
- `WEBUI_URL=https://spudossity-aks-eastus2-01-agents.eastus2.cloudapp.azure.com`.

NetworkPolicy: ingress to the Open WebUI pod only from pods in `gateway` labeled `gateway.networking.k8s.io/gateway-name: agents`. The proxy egress policy `apps/gateway/base/networkpolicy.yaml` gains egress to `agents-chat-dev` on 8080, and egress to TCP 443 outside the cluster so the proxy can reach Google's token endpoint and JWKS. Without that egress, OIDC cannot finish.

## Secrets

Justin creates the Google OAuth client (Web application) and stores the values in `kv-spudossity-dev`. He does not paste the secret into chat or git.

| Key Vault secret | Used as |
| --- | --- |
| `agent-chat-google-client-id` | OIDC client id |
| `agent-chat-google-client-secret` | OIDC client secret, Kubernetes key `client-secret` |
| `agent-chat-webui-secret-key` | `WEBUI_SECRET_KEY`, so Open WebUI sessions survive a pod restart |
| `agent-chat-api-key` | shared bearer key between Open WebUI and the framework |

External Secrets already syncs `kv-spudossity-dev` through `ClusterSecretStore/azure-kv-dev`, whose condition is namespaces matching `.*-dev$` (`apps/external-secrets-stores/base/clustersecretstores.yaml`). The Open WebUI secrets use an `ExternalSecret` in `agents-chat-dev`, as the orchestrator does. The OIDC client secret must be in namespace `gateway`, next to the `SecurityPolicy`. Add `gateway` to that store's namespace conditions. Do not put the client secret in the shared vault.

## Framework chat endpoint

New edge adapter `src/AgentChat/`, hosted by the orchestrator process on a second port, 8081. It calls the existing `ITaskBackend`. A2A, workflows and sessions stay unchanged. No HTTPRoute exposes port 8081. A2A stays internal on 8080.

| Call | Result |
| --- | --- |
| `GET /v1/models` | `{"object":"list","data":[{"id":"orchestrator","object":"model","owned_by":"spudossity"},{"id":"specialist","object":"model","owned_by":"spudossity"}]}` |
| `POST /v1/chat/completions` | one completion, or SSE when `stream` is true |

```ts
type AgentModel = "orchestrator" | "specialist";
interface ChatMessage { role: "system" | "user" | "assistant"; content: string }
interface ChatCompletionRequest { model: AgentModel; messages: ChatMessage[]; stream?: boolean }
interface ChatCompletion {
  id: string; object: "chat.completion"; created: number; model: AgentModel;
  choices: [{ index: 0; message: { role: "assistant"; content: string }; finish_reason: "stop" | "length" }];
}
interface ChatCompletionChunk {
  id: string; object: "chat.completion.chunk"; created: number; model: AgentModel;
  choices: [{ index: 0; delta: { role?: "assistant"; content?: string }; finish_reason: null | "stop" }];
}
```

The stream is `text/event-stream`: one chunk with the role, content chunks, a final chunk with `finish_reason: "stop"`, then `data: [DONE]`. The current task API returns the finished result, not tokens (`tasks/get`). The adapter therefore sends SSE after the run completes, split into chunks. The browser sees a streamed response, not token-by-token generation. Say so in the AC.

The last user message is the task input. Earlier turns come from the session store, which the workflow already loads when `user_id` and `session_id` are set.

Session mapping:

- `userId` = lowercase hex SHA-256 of the trimmed, lowercased `X-OpenWebUI-User-Email`. An email contains `@`, which `SessionIds` rejects.
- `sessionId` = `X-OpenWebUI-Chat-Id` when it matches the session id pattern; otherwise reject with 400.
- `SessionKey` is (`agentName`, `userId`, `sessionId`), so the same chat id from two emails is two sessions.
- Each request gets a new GUID `taskId`. The workflow id stays `agent:{agentName}:{taskId}`.

Trust:

- `Authorization: Bearer <agent-chat-api-key>`. Missing or wrong key: 401.
- Missing `X-OpenWebUI-User-Email`: 401. Present but not in `AGENT_CHAT_ALLOWED_EMAILS`: 403. Comparison is trimmed and case-insensitive.
- NetworkPolicy on the orchestrator allows TCP 8081 only from namespace `agents-chat-dev`, pods labeled `app.kubernetes.io/name: open-webui`. Existing A2A ingress on 8080 is unchanged.
- Open WebUI sends the key as `OPENAI_API_KEY` and forwards `X-OpenWebUI-User-Email` and `X-OpenWebUI-Chat-Id` when `ENABLE_FORWARD_USER_INFO_HEADERS=true`. Those header names are the documented defaults.

## Open WebUI workload

`workloads/agents-chat/`, namespace `agents-chat-dev`, label `spudossity.io/domain: agents`, project `agents`, one path in `clusters/aks-eastus2-01/dev/apps/workloads.yaml`. Env-scoped, like the other workloads.

- Image `crspudossity.azurecr.io/tools/open-webui:v0.14.3`, mirrored from `ghcr.io/open-webui/open-webui:v0.14.3`. Workload images may use `apps/`, `agents/` or `tools/` (`scripts/check-image-mirror.py`). Pin the tag; Renovate can bump it.
- Replicas 1. Volume `/app/backend/data` is `emptyDir`. No PVC. Gatekeeper `block-persistent-disks` stays as it is.
- `OPENAI_API_BASE_URL=http://orchestrator.orchestrator-dev.svc.cluster.local:8081/v1`, `ENABLE_OPENAI_API=true`, `ENABLE_OLLAMA_API=false`, `ENABLE_FORWARD_USER_INFO_HEADERS=true`.
- Telemetry: leave `ENABLE_OTEL` unset, which exports nothing. No separate analytics opt-out variable was found in the environment reference.
- Resources: requests 100m CPU and 512Mi memory, limits 500m and 1Gi. This is a budget, not a measurement. A 2024 discussion gives 16GB RAM as a minimum, but that figure includes local models ([discussion #736](https://github.com/open-webui/open-webui/discussions/736)). This deployment runs no model. Standard_D2s_v5 has 2 vCPU and 8 GiB, and the proxy already requests 512Mi. Measure the pod after rollout and lower the request if it idles well below 512Mi.
- HTTPRoute `agents-chat` in `agents-chat-dev`, label `spudossity.io/expose: "true"`, parent `gateway/agents` listener `https`, path `/`, backend port 8080. WebSocket upgrade and unbuffered streaming are required by the proxy requirements above; Envoy passes both by default.
- Container port 8080, non-root, read-only root filesystem, `emptyDir` for `/tmp`, matching the workload template.

## Persistence later

One change in `workloads/agents-chat/base/deployment.yaml`: add `DATABASE_URL` with the Postgres URL from Key Vault. SQLite on the emptyDir is the default when `DATABASE_URL` is unset. Raising replicas is a later choice, not required for persistence. Session memory in the framework is separate and still lost on restart until a persistent `ISessionStore` exists. That is outside this change.

## Rollback and removal

Revert the gitops rows. The namespace `agents-chat-dev` is `Prune=false`, like `games-dev`, so delete it explicitly, with Justin's yes. Do not delete `AppProject/agents`; other agents use it. Remove the Gateway, EnvoyProxy, Certificate, issuer and SecurityPolicy. Destroy `live/dev/agents-ip`. Delete the four Key Vault secrets. Remove the Google OAuth client.

## Acceptance criteria

| # | Criterion | Test |
| --- | --- | --- |
| C1 | An unauthenticated request to `https://spudossity-aks-eastus2-01-agents.eastus2.cloudapp.azure.com/` is redirected to Google sign-in. | QA curl, weekday cluster |
| C2 | `curl` with header `X-Auth-Request-Email: spudoss@gmail.com` and no session cookie is redirected to Google or returns 401. It does not reach Open WebUI as that user. | QA curl |
| C3 | From a pod in another namespace, a connection to the Open WebUI Service on 8080 fails. From the `agents` gateway proxy it succeeds. | QA, temporary test pod |
| C4 | `POST /v1/chat/completions` on orchestrator port 8081 returns 401 when the bearer key is missing or wrong, 401 when `X-OpenWebUI-User-Email` is missing, and 403 when that email is not in `AGENT_CHAT_ALLOWED_EMAILS`. | agent-framework integration test |
| C5 | Two synthetic emails, allowed only in the test, with the same `X-OpenWebUI-Chat-Id`, cannot read each other's session. The session key includes the hashed email. | agent-framework unit test |
| C6 | The SecurityPolicy authorization rule allows only an email listed in `apps/gateway/agents-chat/allowlist.yaml` with `email_verified=true`, and denies by default. Until the follow-up PR, the list is `spudoss@gmail.com` and the one QA test email. A Google account that is on neither list is denied. | gitops config test of the rendered SecurityPolicy; live check with a Google account that is not allowlisted, if one is available |
| C7 | Restarting the Open WebUI pod loses chats stored on the emptyDir. The rendered workload has no PersistentVolumeClaim, and Gatekeeper denies one. | QA restart; gitops policy test |
| C8 | A chat reply arrives as `text/event-stream` and ends with `data: [DONE]`. Token-by-token generation is not required, because the task API returns the finished result. | QA browser, and adapter test |
| C9 | At 375px width the chat page, message box and sidebar can be used without horizontal scrolling. | QA phone or browser viewport |
| C10 | Signed in as `spudoss@gmail.com`, and separately as the QA test account, a chat message gets a reply. | QA browser |
| C11 | Signed in as each allowed account, the chat completion response is `text/event-stream` and ends with `data: [DONE]`. Token-by-token generation is not required. | QA browser network panel |
| C12 | UI isolation: a chat created by `spudoss@gmail.com` is not listed or openable by the QA test account, and a chat created by the QA test account is not listed or openable by `spudoss@gmail.com`. | QA, two browser profiles |
| C13 | API isolation: from a pod allowed to reach orchestrator port 8081, the same `X-OpenWebUI-Chat-Id` sent once as `spudoss@gmail.com` and once as the QA test email returns only that email's own session. Neither response contains the other account's messages. | QA or integration test |
| C14 | After the follow-up PR removes `spudossity@gmail.com` from `apps/gateway/agents-chat/allowlist.yaml`, signing in with `spudossity@gmail.com` is denied, and `spudoss@gmail.com` can still sign in and chat. | QA browser, after that PR |

## Build rows

| Row | Repo | Scope | Depends on |
| --- | --- | --- | --- |
| 1 | infra | `live/dev/agents-ip` using `modules/ingress-ip`: `pip-aks-infra-dev-agents`, DNS label `spudossity-aks-eastus2-01-agents`. No secret values in git. | — |
| 2 | agent-framework | `src/AgentChat` on orchestrator port 8081, models and chat completions, auth checks against `AGENT_CHAT_ALLOWED_EMAILS`, session mapping, tests C4, C5, C8 | — |
| 3 | gitops | Second Gateway, EnvoyProxy, hostname, certificate, issuer, SecurityPolicy, allowlist file `apps/gateway/agents-chat/allowlist.yaml`, secret-store namespace, NetworkPolicies, Gatekeeper and check-gator pins | 1 |
| 4 | gitops | Open WebUI workload, namespace, ApplicationSet path, HTTPRoute, image mirror entry | 2, 3 |
| 5 | gitops | After QA passes, remove `spudossity@gmail.com` from `apps/gateway/agents-chat/allowlist.yaml` and from the two copies that CI checks, leaving only `spudoss@gmail.com` (C14: `spudossity@gmail.com` is denied); Justin then removes `spudossity@gmail.com` from the Google test users | 4, QA pass |
| 6 | docs | Mark this design accepted after rollout | 5 |
| Justin | Google Cloud | Remove `spudossity@gmail.com` from the OAuth consent screen test users, after row 5 | 5 |
| Justin | Google Cloud | Create the OAuth client with the redirect URI and origin above. Add `spudoss@gmail.com` and the one QA test account as consent-screen test users. Store the client id, client secret, `WEBUI_SECRET_KEY` and API key in `kv-spudossity-dev`. Give the QA email to DevOps for the allowlist file. | before 3 syncs |

Each code row is one repo and one PR. Rows 3 and 4 are larger than 15 minutes because of the admission pins; keep them separate anyway, as requested.

## Open questions

- Does Envoy match boolean `email_verified` against the string `"true"`? Row 3 checks this. If not, the design needs another claim check before exposure.
- Resolved: the QA test email is `spudossity@gmail.com`.
