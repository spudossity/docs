# Design: Games area (hub + Sudoku)

- **Status:** Accepted (rolled out)
- **Parent Feature issue:** [spudossity/.github#66](https://github.com/spudossity/.github/issues/66)
- **Conformance sign-off:** approved by Architect, 2027-01-02. AC2/AC11/AC15 confirmed by Justin's real-device check; see https://github.com/spudossity/.github/issues/66#issuecomment-8305168365
- **ADR:** none new. This design reuses [ADR 0002](../decisions/0002-compute-aks-argocd.md) and [ADR 0004](../decisions/0004-ingress-in-cluster-gateway.md).

Labels: **measured** means read from the repo at the SHA named below, from a cited source on 2027-01-01, or from the prototype run named below. **inferred** means reasoned from manifests or docs, not observed live. **guess** means unverified.

Sources (measured): gitops `b016313`, infra `8c5c67a`, agent-framework `bc5163d`, docs `0234b47`.

## Context

Justin wants a games landing page on the dev AKS cluster (`aks-eastus2-01`) that installs as a PWA on his iPhone and as a Chrome app on his Mac. Sudoku is the first game. It needs a large bank of puzzles at several difficulty levels so his son can learn the game, and more games will follow.

The cluster starts at 13:17 UTC and stops at 23:23 UTC, Monday to Friday (7:17 AM to 5:23 PM CT in winter; [ingress.md](ingress.md), measured). The installed app therefore has to work fully offline, including on weekends.

There is one public hostname, `spudossity-aks-eastus2-01-dev.eastus2.cloudapp.azure.com` (`apps/gateway/hostname/hostname.yaml`, measured). Ingress rows 5 and 6 are still open: [gitops#245](https://github.com/spudossity/gitops/issues/245) (gateway NetworkPolicy, route checks) and [gitops#246](https://github.com/spudossity/gitops/issues/246) (expose the LoadBalancer) (measured). The public certificate currently comes from `letsencrypt-staging` (measured).

## Goals and non-goals

Goals:

- A mobile-first hub at `/games/` that launches any catalogued game at `/games/<game>/`.
- One installed app covers every game, on iPhone and on Chrome for macOS.
- Every catalogued game, and every Sudoku puzzle, plays offline after one online visit.
- Installed apps update without reinstalling and keep saved progress.
- Adding or removing one game touches only that game's folder and one catalog entry.
- Removing the whole feature leaves no residue.

Non-goals:

- Accounts, cloud sync, leaderboards, a backend, or any server-side state.
- A custom domain or host-based routing.
- Claiming `/`.
- Runtime puzzle generation in the client.
- Separate installs, images or service workers per game.

## Decision summary

| Topic | Decision |
| --- | --- |
| Repo | New public monorepo `spudossity/games`, created through Lead Engineer |
| Client | TypeScript + Vite, plain DOM, no UI framework; Vitest and Playwright |
| Delivery | One image with the hub and every game; one release-please release `vX.Y.Z` |
| Cluster | New domain `games`, one namespace `games-dev`, one Application, Deployment, Service and HTTPRoute |
| Routing | `PathPrefix /games/`, Vite base `/games/`, no URL rewrite |
| PWA | One manifest and one service worker `/games/sw.js`; precache the whole site at install |
| Sudoku bank | Committed; 7 levels with per-level counts in the small-grid addendum (originally 5 levels, 1,000 each) |
| Saved data | localStorage, keys prefixed `<gameId>:` |
| Shared TLS | Shared ingress certificate stays Let's Encrypt production after removal |

## Components and data flow

1. A release in `spudossity/games` builds one static site and pushes one image to ACR with GitHub OIDC.
2. Renovate opens a gitops PR that bumps the image tag in `workloads/games/overlays/aks-eastus2-01/dev/kustomization.yaml`. Argo CD syncs it.
3. On a weekday, while the cluster is up, the player opens `/games/` over HTTPS. Envoy forwards the request unchanged to nginx. The service worker precaches the entire site.
4. The player installs the app and opens it from the Home Screen or Dock once, still online. Later launches, including offline ones, are served only from the cache.

```mermaid
flowchart LR
    R[spudossity/games release] --> ACR[ACR apps/games:X.Y.Z]
    ACR -.->|Renovate| G[gitops workloads/games]
    G --> A[Argo CD: dev-games in games-dev]
    B[iPhone or Chrome] --> E[Envoy gateway/public-gateway]
    E -->|/games/ no rewrite| A
    B --> C[Cache Storage games-X.Y.Z + localStorage]
```

## Decisions

### 1. Repository and release

Use one monorepo, `spudossity/games`, separate from agent-framework because it is a different domain with a different lifecycle. Deleting everything removes one repository, and deleting one game removes one folder and one catalog entry.

The design uses one delivery unit: one image (`games`) bundles the hub and every game, and one single-package release-please config produces `vX.Y.Z`. There are no per-game tags, path filters or manifest-mode releases. The trade-off is that every release, deploy and rollback covers the hub and all games together. That is acceptable at this size.

Mirror agent-framework's workflows (`agent-framework/.github/workflows/release.yml` and `build-push.yml`, measured):

- Call the reusable release workflow `spudossity/actions/.github/workflows/release.yml@3f5f9b7828e8c8cba9f1dc76836fa3512608078e # v0.7.1`.
- On release, build and push with `azure/login` OIDC, `docker/setup-buildx-action` and `docker/build-push-action`, all pinned to commit SHAs.
- Pull requests build the image without pushing.
- Renovate auto-discovers `spudossity/*` (`gitops/apps/renovate/base/config.js:3-4`, measured) and bumps the dev overlay image. Add `renovate.json` extending `github>spudossity/.github` for base-image and action updates.

**ACR path correction (measured).** `gitops/scripts/check-image-mirror.py:25` accepts workload images only under `crspudossity.azurecr.io/(apps|agents|tools)/<name>:<tag>`. The Renovate org preset (`spudossity/.github` `default.json`) applies first-party update rules only to the same three prefixes. Publish to **`crspudossity.azurecr.io/apps/games:X.Y.Z`**. An ACR repository literally named `games` would fail CI and would need a change to both shared configs. Workload images must carry a tag; digest-only references are rejected there.

**OIDC correction (measured).** The existing federated identity is bound to `repo:spudossity@370419483/agent-framework@1507085864:environment:dev` (`infra/live/_envcommon/agent-framework-identity.hcl:34`). The new repo cannot reuse it. Add an infra unit `infra/live/dev/games-identity` with its own identity `id-games-dev` and `AcrPush`, using the same module. Then create the `games` repo's `dev` environment variables and share the release App secrets with the repo.

**Federated subject.** After the repo is created, read its numeric `id` and `owner.id` from the GitHub API and set exactly one federated subject:

```text
repo:spudossity@370419483/games@<games-repo-id>:environment:dev
```

GitHub uses immutable owner and repository IDs in the default `sub` claim for repositories created after July 15, 2026; a job that references an environment gets an `:environment:<name>` suffix ([GitHub OIDC reference](https://docs.github.com/en/actions/reference/security/oidc), measured). GitHub also puts the numeric ID in the separate `repository_id` claim, but a standard Azure federated credential matches the token's issuer and `sub` ([Microsoft Entra, immutable GitHub subjects](https://learn.microsoft.com/en-us/entra/workload-id/workload-identities-github-immutable-subjects), measured). Azure does not support wildcards in federated credential values ([Microsoft Entra, create a federated credential](https://learn.microsoft.com/en-us/entra/workload-id/workload-identity-federation-create-trust), measured). The immutable `sub` therefore binds the repo ID and the `dev` environment without a custom subject template or the preview flexible-credential feature. Keep the repository's default subject settings, check `GET /repos/spudossity/games/actions/oidc/customization/sub` before applying, and restrict the `dev` environment's deployment branches to `main`. Do not add a second, name-only subject.

**Image.** Multi-stage Dockerfile: build with a digest-pinned Node image, copy the site into digest-pinned `nginxinc/nginx-unprivileged`. Run as UID 101, with a read-only root filesystem, listening on 8080. Mount an `emptyDir` at `/tmp` for nginx pid and temp files. No backend. The cluster pulls only the final image from ACR.

The cache name and the version shown to the player both come from the release-please tag. Pass `ARG GAMES_VERSION` from the release tag (without the leading `v`) into the build. Local and PR builds use `0.0.0-dev`.

### 2. Domain and admission

The hub and its games are not agents. Do not label the namespace `agents`. Add domain `spudossity.io/domain=games`.

Use one namespace, `games-dev`, for the whole games app. Name the workload `games`: `workloads/games/domain.json` is `{"domain": "games"}`. The validator maps namespace `games-dev` to app `games` (`gitops/scripts/validate-applications.py:368-372`, measured), so the single workload in one namespace fits the existing rule in [domain-boundaries.md](domain-boundaries.md), one namespace per app per env, without changing the namespace mapping. Adding a game adds no cluster object. The namespace NetworkPolicy covers every pod in `games-dev`.

After [gitops#246](https://github.com/spudossity/gitops/issues/246) (ingress row 6) restores the `https` listener, widen its selector in `apps/gateway/overlays/aks-eastus2-01/gateway.yaml` from `values: [agents]` to `values: [agents, games]`. Before exposure the Gateway has only the `http` listener, which stays `from: Same`. No new listener or label.

**Why a new domain is worth that line.** The alternatives were to put the app in `agents`, or to admit the namespace through a different listener selector. Putting it in `agents` would mislabel a public children's app, let `AppProject/agents` deploy across both kinds of apps, and give the namespace the label that Temporal admits (`apps/temporal/base/networkpolicy.yaml`, measured). A different selector kind still edits the shared Gateway, and an extra condition would have to combine with the existing one. The `games` domain costs one Gateway line plus the registrations below, all removed together.

Registration list, checked against gitops `b016313` (measured):

| Location | Change | Required |
| --- | --- | --- |
| `clusters/aks-eastus2-01/platform/projects/games.yaml` (new) | `AppProject/games`, modeled on `agents.yaml`: source is the gitops repo only, destination `games-dev` only, `clusterResourceWhitelist: []`, same blacklist as `agents` plus the cert-manager kinds required by gitops#245 (`cert-manager.io/Certificate`, `Issuer`, `CertificateRequest`, `acme.cert-manager.io/*`). The `projects` Application syncs the whole directory at wave -1. | yes |
| `scripts/validate-applications.py:466` | Add `"games": []` to `DOMAIN_CLUSTER_RESOURCES`. An unpinned AppProject fails CI. | yes |
| `clusters/aks-eastus2-01/platform/projects/domain-namespaces.yaml` | Add destination `games-dev`. | yes |
| `clusters/aks-eastus2-01/dev/namespaces/games-dev.yaml` (new) | One multi-document file with `Namespace/games-dev` (label `spudossity.io/domain: games`), its `ResourceQuota` and its `LimitRange`. | yes |
| `clusters/aks-eastus2-01/dev/namespaces/kustomization.yaml` | Add `- games-dev.yaml`. | yes |
| `clusters/aks-eastus2-01/dev/apps/games.yaml` (new) | ApplicationSet `dev-games`, modeled on `workloads.yaml`, listing only `workloads/games/overlays/aks-eastus2-01/dev` plus the required `_template` exclusion. Project and domain label `games`. It generates exactly one Application, `dev-games`. The root app discovers `*/apps/*.yaml` (`clusters/aks-eastus2-01/root-app.yaml`). | yes |
| `workloads/games/` (new) | Workload manifests and `domain.json`. | yes |
| `apps/gateway/overlays/aks-eastus2-01/gateway.yaml` | Add `games` to the `https` selector, after gitops#246 (ingress row 6) restores the `https` listener. | yes |
| `apps/gateway/base/networkpolicy.yaml` (created by gitops#245) | Add one egress peer for `games-dev` on TCP 8080, in peer form (a), as ingress.md lockdown item 9 requires. | yes |
| `scripts/check-gator.py` | Add the narrow no-rewrite route exception below. The NetworkPolicy peer allowlist itself is generic and needs no domain entry: the `games` policy uses peer form (a). | yes, for routing |
| `scripts/test_gateway.py:189-217` | Update route-admission tests: `games-dev` is admitted on `https`; other namespaces without an allowed domain are still rejected. Derive the expected admitted set from both domains instead of treating every non-agent namespace as rejected. | yes |
| `scripts/test_projects.py` | Extend the HTTPRoute permission test to `games.yaml`. | yes |

No change is needed in these places (measured):

- Gatekeeper constraints in `apps/gatekeeper-policies/base/constraints/` match all namespaces except named platform exclusions. They contain no domain list.
- There is no Kyverno in gitops; Gatekeeper is the admission controller.
- `apps/temporal/base/networkpolicy.yaml` admits only `agents`. Leave it that way; games needs no Temporal.
- `agents` AppProject and the `dev-workloads` ApplicationSet stay unchanged.
- `renovate.json` in gitops needs no change for `apps/games`.
- `scripts/validate-applications.py` derives domains from `workloads/*/domain.json`; only `DOMAIN_CLUSTER_RESOURCES` is a fixed list.

An ApplicationSet is used because `check_appsets()` requires every workload's overlay to be listed in exactly one domain ApplicationSet (`scripts/validate-applications.py:585-591`, measured), and [overview onboarding](../overview.md#onboarding-a-new-domain) prescribes one per domain. A standalone Application would need a validator change for no gain.

### 3. Route

One HTTPRoute in `games-dev`, label `spudossity.io/expose: "true"`:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: games
  namespace: games-dev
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
            value: /games/
      filters:
        - type: ResponseHeaderModifier
          responseHeaderModifier:
            set:
              - name: X-Content-Type-Options
                value: nosniff
              - name: X-Frame-Options
                value: DENY
              - name: Referrer-Policy
                value: no-referrer
      backendRefs:
        - name: games
          port: 8080
```

No `spec.hostnames`. `/` stays unclaimed and keeps returning the Gateway's 404.

**Deviation from ingress.md.** The default app route uses `URLRewrite` `ReplacePrefixMatch: /`, so existing apps keep serving at `/` ([ingress.md](ingress.md#gateway-routes-and-ownership)). The games app is new and is a PWA. Building it with Vite bases `/games/` (hub) and `/games/<game>/` keeps the browser URL, the asset URLs, the manifest `id`, `scope` and `start_url`, and the service worker scope identical. There is no rewritten path whose trailing slash or relative links can fall outside the installed scope. A rewrite also makes redirects ambiguous, because nginx would generate redirects for the internal path.

`scripts/check-gator.py`, as extended by gitops#245, requires every app route rule to match `PathPrefix /<app>` and to carry `URLRewrite ReplacePrefixMatch /` ([ingress.md](ingress.md#check-gator-delta)). Add one exception: workload `games`, namespace `games-dev`, route path `/games` or `/games/`, with **no** URLRewrite. Reject a games route that has a rewrite, and keep requiring rewrites for every other app. Gateway API PathPrefix matching is element-wise, so treat trailing slashes as equal for this app only. Other checks (opt-in label, parent, no hostnames, security headers, overlap, app ingress policy) still apply.

**Redirects.** Gateway API PathPrefix `/games/` also matches `/games`, because matching is by path element. nginx handles the rest:

- `location = /games { absolute_redirect off; return 301 /games/; }`
- For each catalogued game, the build writes an exact nginx location `= /games/<id>` that returns 301 to `/games/<id>/`, with `absolute_redirect off`.
- Unknown paths return 404. Do not add a catch-all SPA fallback.

Putting redirects in nginx keeps the HTTPRoute to a single PathPrefix rule, which the existing path-ownership check allows; an `Exact` rule would need another check-gator exception.

**Content Security Policy.** nginx sends this header with `add_header ... always`, including on redirects and error responses:

```text
Content-Security-Policy: default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'
```

The three required Gateway API response headers stay on the HTTPRoute. nginx drops inherited `add_header` directives in any location that defines its own `add_header`. Put the CSP in one header snippet, include it at server level, and include it again in every location that sets its own `Cache-Control` header.

No additional CSP directive is needed:
- Vite production builds emit external script and stylesheet files. Keep all scripts and styles in external files, and use no inline `<style>`, `<script>` or event-handler attributes. Dynamic changes use CSS classes or the CSSOM (`element.style.setProperty`), which CSP permits.
- Vite inlines assets smaller than 4 KiB as `data:` URLs by default ([Vite build options, assetsInlineLimit](https://vite.dev/config/build-options#build-assetsinlinelimit), measured). Set `build.assetsInlineLimit: 0` so icons, images and other assets remain separate same-origin files. Do not add `data:` or `blob:` to the policy.
- Manifests, service workers and fetches fall back to `default-src` ([MDN, Content-Security-Policy](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Content-Security-Policy), measured), and all of them are same-origin.
- `base-uri` and `object-src` close two remaining paths at no cost; `base-uri` does not fall back to `default-src`.

The `/games/sw.js` response must not send `Service-Worker-Allowed`, so the worker cannot register a scope broader than `/games/`.

### 4. Hub, catalog and storage

The hub owns `hub/games.json`, emitted unchanged as `/games/games.json`. Each entry is one line, so adding or removing a game is a one-line diff. The hub reads only this file. Games never read it. No runtime discovery.

The hub is an independent build entry in its own folder, delivered in its own PR before Sudoku. Tests cover an empty catalog and fixture entries. The first public release includes Sudoku.

Every game is a separate Vite entry. The root build script reads `hub/games.json`, builds `hub/` into `dist/` and each catalogued game into `dist/<id>/`, with base `/games/<id>/`. It then writes `dist/sw.js` with the release version and the list of every emitted file. The build fails if a catalog entry has no folder, a folder under `games/` has no catalog entry, or two entries share an id. Building from the catalog means a new game adds no build or CI entry.

No shared runtime library. The only shared client script is the hub-owned `/games/pwa.js`, which registers and updates the single service worker. Every page loads it with a script tag, because game pages also need to check for updates and show the update prompt. That is the one justified shared piece.

**localStorage.** Every key is `<gameId>:<name>`. Reserve `hub` for hub settings; a catalog id cannot be `hub`. Resetting a game deletes only its own prefix.

**Removed-game data: purge it.** Service workers cannot access localStorage, and only the hub page knows the previous catalog. The hub stores the list of game ids it has seen in `hub:known-games`. On every hub launch, after reading the catalog from its own cache, the hub deletes all localStorage keys starting with `<id>:` for each previously known id that is no longer in the catalog, then writes the current list. It never deletes keys whose prefix it has not recorded, and never deletes `hub:` keys. Purging is deliberate: a removed game leaves no saved data behind.

### 5. Offline and installation

One install covers every game. The hub is the only installable app. There is one service worker, `/games/sw.js`, registered with `scope: "/games/"`. It precaches the hub and every catalogued game from a file list generated at build time from `hub/games.json`. Games register no service worker and link no separate manifest.

| Install model | Offline | Updates | Decision |
| --- | --- | --- | --- |
| One Games PWA, one service worker | One online visit caches every game | One cache swap updates hub and all games | **Final** |
| One PWA per game | Each game must be opened online before it works offline, unless another worker warms it | Each game updates separately; more registrations and nested scopes | Rejected |

**Cache.** The cache name is `games-<version>`. `install` uses `cache.addAll()` for the whole list with `cache: "reload"`; if any file fails, installation fails and the old worker stays active. `activate` deletes every other cache whose name starts with `games-` and leaves all other caches alone. Nothing is fetched lazily: the build emits no uncached chunks, and all fonts are system fonts.

**Fetch.** The worker handles only GET requests under `/games/`.

- Navigations to `/games/` or `/games/<id>/` return that page's cached `index.html` from the current cache. Query strings and fragments do not create new cache entries.
- A navigation to `/games/<id>` without a trailing slash, where `<id>` is a game in this release's build, is normalized by the worker by adding `/`, and the worker serves the cached `/games/<id>/` shell. All asset URLs in that shell are absolute paths under `/games/<id>/`, so the missing slash does not break them.
- **`/games` without a trailing slash** is outside the worker's scope `/games/`, because service worker scope matching is a string prefix match. The worker never receives that navigation. Do not widen the scope to `/games`, because that would also match sibling paths such as `/games-other/`. Online, nginx returns 301 to `/games/`; offline, the browser shows its network error. The installed app starts at `/games/`, and every app link uses a trailing slash, so normal use never depends on this URL.
- Other files under `/games/` are served from the current cache.
- A request outside `/games/` is not handled.
- If a file under `/games/` is missing from the cache, return 404 offline. Do not substitute another game's page.
- The worker never controls `/` or any sibling path such as `/games-other/`, because service worker matching is a prefix match on the scope string ([Service Worker spec, Match Service Worker Registration](https://w3c.github.io/ServiceWorker/#match-service-worker-registration), measured). The trailing slash in `/games/` provides that boundary.

The first installed worker calls `clients.claim()` only when no previous version exists. The hub shows whether the app is ready for offline use, and tells the player to wait for that state before leaving.

**Removing a game from devices.** The next release builds a new file list without that game. Its worker precaches `games-<newVersion>`, and on activation deletes the old `games-*` caches. No per-game unregistration is needed. The hub page then purges that game's localStorage, as described above.

**Manifest and HTML**, only for the whole app. Game pages link to the same `/games/manifest.webmanifest`.

```json
{
  "id": "/games/",
  "name": "Games",
  "short_name": "Games",
  "start_url": "/games/",
  "scope": "/games/",
  "display": "standalone",
  "theme_color": "#1f3a5f",
  "background_color": "#ffffff",
  "icons": [
    { "src": "/games/icons/icon-192.png", "sizes": "192x192", "type": "image/png", "purpose": "any" },
    { "src": "/games/icons/icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "any" },
    { "src": "/games/icons/icon-maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable" }
  ]
}
```

Include `<link rel="apple-touch-icon" sizes="180x180" href="/games/icons/apple-touch-icon.png">`, `<meta name="apple-mobile-web-app-capable" content="yes">`, `<meta name="mobile-web-app-capable" content="yes">` and `<meta name="apple-mobile-web-app-title" content="Games">`.

**iOS facts.**

- Service workers run in Safari and in web apps saved to the Home Screen ([WebKit, Workers at Your Service](https://webkit.org/blog/8090/workers-at-your-service/), measured). The service worker API is exposed only in secure contexts ([Service Worker spec, ServiceWorkerContainer](https://w3c.github.io/ServiceWorker/#service-worker-container-interface), [MDN, Using Service Workers](https://developer.mozilla.org/en-US/docs/Web/API/Service_Worker_API/Using_Service_Workers), measured). A Let's Encrypt staging certificate is not trusted, so Safari will refuse the connection before the worker can register (inferred).
- Install from Safari with Share, then Add to Home Screen. A manifest with `display: standalone` opens as a Home Screen web app ([WebKit, Web Push for Web Apps](https://webkit.org/blog/13878/), measured). iOS 26 opens every added site as a web app by default, and still uses the manifest and icons when present ([WebKit, Safari 26.0](https://webkit.org/blog/16993/webkit-features-in-safari-26-0/), measured).
- `apple-touch-icon` and `apple-mobile-web-app-capable` remain supported ways to set the icon and standalone behavior ([Apple, Configuring Web Applications](https://developer.apple.com/library/archive/documentation/AppleApplications/Reference/SafariWebContent/ConfiguringWebApplications/ConfiguringWebApplications.html), measured; Safari 26.0 article above).
- Links inside the manifest scope open inside the installed web app ([Apple WWDC23, What's new in web apps](https://developer.apple.com/videos/play/wwdc2023/10120/), measured). So `/games/` → `/games/sudoku/` → `/games/` stays in the app. Use normal same-window links, with no `target="_blank"`.
- WebKit deletes script-writable storage, including localStorage and service worker registrations and caches, after 7 days of no user interaction. The domain of a Home Screen web app is exempt from that 7-day cap, and its data is isolated from Safari ([WebKit Tracking Prevention](https://webkit.org/tracking-prevention/), measured). Safari can still evict best-effort data under storage pressure ([WebKit, Updates to Storage Policy](https://webkit.org/blog/14403/updates-to-storage-policy/), measured). Because the installed app has separate storage, open the installed app once online until it reports ready for offline use (inferred from that isolation). Call `navigator.storage.persist()` from the installed app; WebKit grants it heuristically, considering whether the site is a Home Screen web app (same source, measured).

**Chrome facts.** Chrome requires HTTPS and a manifest with `name` or `short_name`, 192px and 512px icons, `start_url`, and a display mode such as `standalone`, plus some user engagement ([web.dev, What does it take to be installable?](https://web.dev/articles/install-criteria), measured). Chrome no longer requires a service worker with a fetch handler for installation from the menu, but the install prompt still requires one ([Chrome, Revisiting Chrome's installability criteria](https://developer.chrome.com/blog/update-install-criteria), measured). This app still ships a service worker because offline play is required. Maskable icons are not listed as a Chrome install requirement; include one so the icon fills the platform shape safely ([web.dev, Maskable icons](https://web.dev/articles/maskable-icon), measured).

The first load and the install must happen online on a weekday while the cluster is up.

### 6. Puzzle bank

A build-time generator, `games/sudoku/scripts/generate.ts`, produces `games/sudoku/src/puzzles.json` from a fixed seed. Commit the output. The client never generates puzzles.

- Start from a seeded random solved grid. Remove cells in seeded random order, and keep a removal only if a separate backtracking solver finds exactly one solution (stop counting at two).
- Grade each candidate with the logical solver below and keep it if that level still needs puzzles.
- Generate **1,000 puzzles per 9×9 level, 5,000 total** for the original bank. 1,000 per 9×9 level is a floor. Tiny and Small follow the small-grid addendum.
- Store only `id`, `level`, `givens` (size² characters, `0` = empty, `1`–`size` = given) and `techniques`. No solutions are stored.
- The bank is append-only per level. Preserve every existing puzzle id, its level and its givens across releases. Never remove or replace a puzzle, and never reuse an id. New puzzles are appended with the next unused index for that level.

**Difficulty ladder.** The logical solver tries techniques in the order below and restarts from the first technique after every step. The grade is the hardest technique used in that trace, with the given count separating Beginner and Easy. The ladder applies to 9×9; Tiny and Small are defined in the small-grid addendum.

| Level | Techniques added at this level | Rule for `grade()` |
| --- | --- | --- |
| Beginner | Naked single, hidden single | Uses only singles, and has at least 40 givens |
| Easy | No new technique; fewer clues | Uses only singles, and has fewer than 40 givens |
| Medium | Naked pair, hidden pair, pointing, claiming | Hardest technique is one of these |
| Hard | Naked triple, hidden triple, X-Wing | Hardest technique is one of these |
| Expert | Swordfish, XY-Wing | Hardest technique is one of these |

Reject puzzles the logical solver cannot finish, so every puzzle can be solved without guessing.

**Size.** A throwaway Node prototype generated 5,000 puzzles with unique solutions (1,000 with 45, 34, 30, 26 and 24 target givens) and serialized them in this record shape, with representative technique lists (measured, 2027-01-01):

| Form | Measured size |
| --- | --- |
| Compact JSON | 987,001 bytes (about 987 KB, 197 bytes per puzzle) |
| gzip level 6 | 179,408 bytes |
| gzip level 9 | 177,424 bytes |
| Brotli | 136,121 bytes |

The earlier estimate of about 90 bytes per puzzle, or 450 KB raw, counts little beyond the 81-character grid. Ids, level names and technique lists roughly double it. The prototype puzzles were not graded by the full logical solver, so the final file may differ slightly (inferred). 987 KB is still small enough to precache, so keep the readable record shape.

**Solve time.** The same prototype solved all 5,000 puzzles with a backtracking solver that picks the cell with the fewest candidates: median 0.038 ms, p95 0.138 ms, maximum 0.923 ms, total 261 ms, on an Intel Xeon running Node v24.24.0 (measured). Even if an iPhone is 10 times slower, one solve stays far below a frame (inferred). Compute the solution once when a puzzle is opened and keep it in memory. Do not store solutions. QA confirms this with the WebKit timing test in AC35.

**Quotas.** Safari, including Home Screen web apps, allows an origin up to 60% of total disk space ([WebKit, Updates to Storage Policy](https://webkit.org/blog/14403/updates-to-storage-policy/), measured). Chrome allows an origin up to 60% of total disk space ([web.dev, Storage for the web](https://web.dev/articles/storage-for-the-web), measured). Even two cached versions during an update are about 2–3 MB (inferred). localStorage is much smaller, a few MB per origin; MDN states a maximum of 10 MiB for Web Storage ([MDN, Storage quotas](https://developer.mozilla.org/en-US/docs/Web/API/Storage_API/Storage_quotas_and_eviction_criteria), measured). Cap each game's undo history and save only puzzles the player has started.

### 7. Learner features and input

- Pencil notes per cell.
- Conflict highlighting, toggled on or off, saved with progress.
- A hint calls the same logical `nextStep()` used by `grade()`. It names the technique, highlights the cells, and shows a short explanation. A hint is applied only when the player chooses to apply it, and applying it is undoable.
- If the board contains a wrong entry, the hint points to that entry instead of deriving a step from an invalid board.
- Undo and redo for entries, notes, erase, hints and restart.
- Progress per puzzle and the in-progress game are saved synchronously after every action and on `visibilitychange` and `pagehide`.
- The puzzle picker lists each level and lets the player open any puzzle or a random unsolved one. Render the picker in pages of buttons from the already loaded bank; paging is only rendering, not fetching.

Input:

| Input | Action |
| --- | --- |
| Tap or click a cell | Select it |
| On-screen digit, or keys `1`–`9` (top row and numpad) | Enter the digit, or toggle that pencil note in notes mode |
| Arrow keys | Move the selection |
| Erase button, Backspace or Delete | Clear the selected cell |
| Notes button, or `N` | Toggle notes mode |
| Undo button, Ctrl+Z or Cmd+Z | Undo |
| Redo button, Ctrl+Shift+Z, Cmd+Shift+Z or Ctrl+Y | Redo |
| `H` | Show a hint |

Ignore game shortcuts while a select, input or dialog has focus, except where the dialog defines its own keys. Given cells cannot be changed.

## Layout

Portrait iPhone is the primary target. The minimum viewport is 375×667 (iPhone SE).

- Set `<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">`. Do not set `user-scalable=no` or `maximum-scale`, so users can still zoom the rest of the page.
- Pad the app by `env(safe-area-inset-top)`, `right`, `bottom` and `left`, including in standalone mode. Use `100dvh` for the available height.
- In portrait, the square board fills the width between the left and right safe-area insets. Below it are the toolbar (notes, undo, redo, hint, erase), the hint line, and a 3×3 digit pad within thumb reach.
- A 1×9 pad cannot give each digit 44 pt on a 375 pt screen (9 × 44 = 396), so use the 3×3 pad.
- Apple's minimum control size on iOS is 44×44 pt ([Apple HIG, Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility), measured). Treat 1 CSS px as 1 pt at the default viewport scale. Every control outside the board, including hub tiles, is at least 44×44 CSS px.
- **Board cells (accepted by Lead Engineer).** Controls are ≥44pt; board cells fill the width (about 41.7pt at 375pt). Nine cells of 44 pt need 396 pt, which is wider than a 375 or 390 pt iPhone.
- Portrait budget at 375×667: header 44 + board 375 + toolbar 44 + hint line 44 + digit pad 136 + gaps 12 = 655 px (inferred). A longer hint explanation opens in a fixed overlay instead of pushing the board down, and the overlay can scroll within itself.
- The board uses `touch-action: pan-x pan-y`, which disables double-tap and pinch zoom on the board. Safari also emits `gesturestart` for pinch; prevent that event when it starts on the board. The rest of the page keeps normal zoom, and text sizes use `rem` so larger text settings still apply.
- Board cells are buttons, not text inputs, so tapping one does not open the keyboard. Any `input`, `select` or `textarea` uses a font size of at least 16px, which prevents Safari's focus zoom (inferred from Safari behavior). Controls outside the board use `touch-action: manipulation` to disable double-tap zoom there too.
- In landscape and on desktop (from 900 px wide), the board is on the left and the toolbar and digit pad are on the right. The board size is the smaller of the available height and the width left after the side panel.
- The hub shows a grid of large game tiles, each with an icon and name: two columns on a portrait phone, one column if larger text requires it, and more columns as the screen widens. The hub may scroll vertically if there are many games, but it never scrolls horizontally.

## Updates

Every online launch and every resume checks for a new release. The first load and any update need the cluster to be up.

**Cache headers.** nginx serves:

| Files | `Cache-Control` |
| --- | --- |
| `/games/sw.js`, `/games/manifest.webmanifest`, every `index.html` and directory URL, `/games/games.json`, `/games/pwa.js` | `no-cache` |
| Content-hashed files under each app's `assets/` directory, including the puzzle bank | `public, max-age=31536000, immutable` |
| Unhashed icons | `no-cache` |

Serve the manifest as `application/manifest+json` and `sw.js` as JavaScript. Enable gzip for JSON, JavaScript, CSS and the manifest.

**Version.** The release workflow passes the release-please tag to the Docker build. The same value is compiled into the service worker cache name `games-<version>` and into each page's bundle. The hub footer shows the version of the page that is running, so it does not show a new version while the old page is still open. The service worker bytes change on every release because they contain the version; browsers install an update when the worker script differs ([web.dev, The service worker lifecycle](https://web.dev/articles/service-worker-lifecycle), measured).

**Flow.**

1. Register `/games/sw.js` with `{ scope: "/games/", updateViaCache: "none" }`.
2. On every launch, on `pageshow` (including restore from the back/forward cache), on `visibilitychange` to visible, and on the `online` event, if `navigator.onLine`, call `registration.update()`. Throttle repeated calls to one every few seconds.
3. A new worker installs in the background and precaches all files into `games-<newVersion>`. The old worker and its cache keep serving.
4. When the new worker reaches `installed` and an active worker exists, show a non-blocking prompt on the hub and on game pages: **Update ready, tap to refresh**.
5. Tapping the prompt saves any current game, sends `SKIP_WAITING` to the waiting worker, and reloads once on `controllerchange`.
6. If the player ignores the prompt, the browser activates the waiting worker after all app windows close ([same lifecycle article](https://web.dev/articles/service-worker-lifecycle), measured). iOS may suspend a Home Screen app without closing it (inferred). To cover that, a cold launch of the hub that finds a waiting worker applies it before rendering the page, then reloads once. A cold launch directly into a game shows the prompt instead.
7. Never reload automatically while a game is open. If another window accepts an update, the other windows show the prompt and do not reload on their own.

**Other windows.** Each page loads everything it needs, including the puzzle bank, at startup. If another window accepts an update, a page still running the old version keeps playing from memory and shows the prompt; it does not reload itself.

**Failures.** If the device is offline, the cluster is down, `update()` rejects, or any precache request fails, keep the current worker and cache. Play continues. The next successful install or activation removes any partial cache that is not active.

**Saved progress.** Cache activation deletes only Cache Storage entries. It never deletes localStorage. Each game record has `schemaVersion` and a migration function. See Contracts for unknown and newer versions.

**Rollback.** Reverting the image in gitops serves the previous release's `sw.js`. Its bytes differ from the current one, so installed apps treat it as another update and follow the same flow.

**iOS standalone updates.** WebKit states that service workers are available to web applications saved to the Home Screen ([Workers at Your Service](https://webkit.org/blog/8090/workers-at-your-service/), measured), and that Home Screen web apps use web app manifests and service workers ([Safari 26.0](https://webkit.org/blog/16993/webkit-features-in-safari-26-0/), measured). No WebKit documentation was found that separately describes `registration.update()` in iOS standalone mode or states an update delay for it. A new worker normally waits until existing clients are gone ([web.dev lifecycle](https://web.dev/articles/service-worker-lifecycle), measured). An iOS Home Screen app resumed from the background may not perform a new navigation, which is why the app also checks when it becomes visible (inferred). Depending on when iOS suspends or terminates the app, an update may need an extra launch to appear (inferred). The live v1 → v2 check on an installed iPhone app verifies this.

## Module boundaries

| Path in `spudossity/games` | Owns |
| --- | --- |
| `package.json`, `tsconfig.json`, `scripts/build.ts` | Shared TypeScript, Vite, Vitest and Playwright tooling; builds one `dist/` from the catalog |
| `hub/games.json` | Catalog |
| `hub/index.html`, `hub/src/main.ts` | Hub tiles, catalog rendering, purge of removed games' saved data |
| `hub/sw.ts`, `hub/public/` | The single service worker, manifest and app icons |
| `hub/src/pwa.ts` | `/games/pwa.js`: registration, update checks and the update prompt |
| `games/sudoku/src/types.ts` | Sudoku domain types and boundary parsers |
| `games/sudoku/src/search.ts` | Backtracking solver: count solutions and compute the unique solution |
| `games/sudoku/src/logic.ts` | Logical techniques, `nextStep()`, `grade()` and hint text |
| `games/sudoku/scripts/generate.ts` | Seeded generator |
| `games/sudoku/src/puzzles.json` | Committed puzzle bank |
| `games/sudoku/src/game.ts`, `storage.ts`, `ui.ts` | Game reducer, persistence and DOM UI |
| `e2e/` | Playwright tests against the built site |
| `Dockerfile`, `nginx/`, `.github/workflows/` | Image, cache headers, CI and release |

Games do not import from each other. The hub does not import game code.

## Contracts

```ts
// hub/src/catalog.ts
export type GameId = string & { readonly __brand: "GameId" }; // ^[a-z][a-z0-9-]*$, never "hub"

export interface CatalogEntry {
  readonly id: string;          // validated to GameId at build and load time
  readonly name: string;
  readonly path: string;        // must equal /games/<id>/
  readonly icon: string;        // must be under /games/<id>/
  readonly description: string;
  readonly minAge?: number;
}

// games/sudoku/src/types.ts
type Brand<T, B extends string> = T & { readonly __brand: B };
export type Digit = 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9;
export type CellIndex = Brand<number, "CellIndex">;     // integer 0..size²-1, created only by parseCellIndex()
export type Cells<T> = readonly T[] & { readonly __cells: "cells" }; // length size², created only by parseCells()
export type Grid = Cells<Digit | null>;                 // index = row * size + column
export type SolvedGrid = Cells<Digit>;
export type GivenString = Brand<string, "GivenString">; // size² characters, 0 or 1..size
export type PuzzleId = Brand<string, "PuzzleId">;
export type Level = "tiny" | "small" | "beginner" | "easy" | "medium" | "hard" | "expert";

export type SingleTechnique = "naked-single" | "hidden-single";
export type EliminationTechnique =
  | "naked-pair" | "hidden-pair" | "pointing" | "claiming"
  | "naked-triple" | "hidden-triple" | "x-wing"
  | "swordfish" | "xy-wing";
export type Technique = SingleTechnique | EliminationTechnique;

export interface Puzzle {
  readonly id: PuzzleId;
  readonly level: Level;
  readonly givens: GivenString;
  readonly techniques: readonly Technique[];
}

export interface Placement { readonly cell: CellIndex; readonly digit: Digit }
export interface Elimination { readonly cell: CellIndex; readonly digits: readonly [Digit, ...Digit[]] }

export type Step =
  | {
      readonly kind: "place";
      readonly technique: SingleTechnique;
      readonly placements: readonly [Placement];
      readonly cells: readonly CellIndex[];
    }
  | {
      readonly kind: "eliminate";
      readonly technique: EliminationTechnique;
      readonly eliminations: readonly [Elimination, ...Elimination[]];
      readonly cells: readonly CellIndex[];
    };

export type Notes = Brand<number, "Notes">;            // 9-bit mask, 0..511
export type PlayerCell =
  | { readonly value: Digit; readonly notes: 0 }       // a filled cell has no notes
  | { readonly value: null; readonly notes: Notes };

export interface CellChange {
  readonly cell: CellIndex;                             // never a given cell
  readonly before: PlayerCell;
  readonly after: PlayerCell;
}
export type Move = readonly [CellChange, ...CellChange[]];

export interface GameState {
  readonly puzzleId: PuzzleId;
  readonly cells: Cells<PlayerCell>;                    // givens are protected by the reducer
  readonly past: readonly Move[];                       // undo, capped at 100 moves
  readonly future: readonly Move[];                     // redo; cleared by a new move
}
// Only the reducer creates GameState. Selection, notes mode and the displayed hint are transient UI state.

// search.ts
export function countSolutions(grid: Grid): 0 | 1 | 2;  // stops at 2
export function solve(grid: Grid): SolvedGrid | null;   // null unless exactly one solution

// logic.ts: one logical solver for grading and hints
export interface LogicState {
  readonly grid: Grid;
  readonly candidates: Cells<Notes>;
}
export function nextStep(state: LogicState): Step | null;
export function grade(puzzle: Pick<Puzzle, "givens">):
  | { readonly kind: "graded"; readonly level: Level; readonly techniques: readonly Technique[] }
  | { readonly kind: "unsolved" };

export type Hint =
  | { readonly kind: "step"; readonly step: Step; readonly explanation: string }
  | { readonly kind: "wrong-entry"; readonly cells: readonly [CellIndex, ...CellIndex[]] }
  | { readonly kind: "solved" }
  | { readonly kind: "stuck" };

export type StorageKey<G extends string, N extends string> = `${G}:${N}`;

export interface SudokuPuzzleRecordV1 {
  readonly schemaVersion: 1;
  readonly state: GameState;
  readonly completed: boolean;
  readonly updatedAt: string;                    // ISO 8601
}

export type SudokuPuzzleRecord = SudokuPuzzleRecordV1;

export interface SudokuSettingsV1 {
  readonly schemaVersion: 1;
  readonly highlightConflicts: boolean;
  readonly lastPuzzleId: PuzzleId | null;
}

export type Loaded<T> =
  | { readonly kind: "empty" }
  | { readonly kind: "ok"; readonly value: T; readonly migrated: boolean }
  | { readonly kind: "read-only"; readonly reason: "newer" | "unknown" | "corrupt"; readonly raw: string };

export function migrateSudokuPuzzle(raw: unknown): Loaded<SudokuPuzzleRecord>; // never throws
export function loadSudokuPuzzle(id: PuzzleId): Loaded<SudokuPuzzleRecord>;
export function saveSudokuPuzzle(record: SudokuPuzzleRecord): "saved" | "failed" | "blocked";
export function resetGame(gameId: GameId): void; // deletes only keys prefixed <gameId>:
```

Keys are `sudoku:settings`, `sudoku:puzzle:<puzzleId>` and `hub:known-games`. Storage functions take `StorageKey<"sudoku", ...>`, so Sudoku cannot write another game's keys.

Each game has a chain of migrations from version `n` to `n + 1`. Version 1 has an empty chain. A successful migration is written back once.

If the stored version is unknown or newer, or the JSON is corrupt, do not throw and do not delete or overwrite the stored value. Open that puzzle in memory, show a short message that progress for it cannot be saved, and block autosave for that key. The player can explicitly reset that puzzle, which replaces only that key. Other puzzles keep saving. On a quota error, keep playing in memory and show a similar message.

## Cluster workload

Files under `workloads/games/`:

- `domain.json`
- `base/deployment.yaml`, `service.yaml`, `serviceaccount.yaml`, `networkpolicy.yaml`, `kustomization.yaml`
- `overlays/aks-eastus2-01/dev/kustomization.yaml`: image tag, namespace `games-dev`
- `overlays/aks-eastus2-01/dev/httproute.yaml`

The HTTPRoute and NetworkPolicy stay inside `workloads/games/`. Copy the structure of an existing workload, not its agent-specific DNS, telemetry or environment settings.

| Item | Value |
| --- | --- |
| Deployment | 1 replica, image `crspudossity.azurecr.io/apps/games:<X.Y.Z>` set by the overlay |
| Pod security | `runAsNonRoot: true`, `runAsUser: 101`, `runAsGroup: 101`, `seccompProfile: RuntimeDefault`; dedicated ServiceAccount with `automountServiceAccountToken: false` |
| Container security | `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `privileged: false`, drop `ALL` capabilities; no host paths or host namespaces |
| Volumes | One `emptyDir` at `/tmp`. No PVC or other persistent volume |
| Resources | requests `10m` CPU, `32Mi` memory; limits `100m` CPU, `64Mi` memory |
| Quota and LimitRange | Same values as the `agents` defaults in domain-boundaries.md: quota requests `250m`/`512Mi`, limits `1`/`1Gi`, `pods: 4`; LimitRange default request `50m`/`64Mi`, default limit `250m`/`256Mi`. No `requests.storage` |
| Probes | HTTP GET `/games/` on port 8080 for readiness and liveness |
| Service | `games`, `type: ClusterIP`, port 8080 → 8080; no NodePort, no `externalIPs` |

One NetworkPolicy, `default-deny`, selects all pods in `games-dev` (`podSelector: {}`), with `policyTypes: [Ingress, Egress]` and no egress rules. Its only ingress rule allows TCP 8080 from one peer:

```yaml
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: gateway
          podSelector:
            matchLabels:
              app.kubernetes.io/name: envoy
              app.kubernetes.io/component: proxy
              gateway.networking.k8s.io/gateway-name: public
      ports:
        - protocol: TCP
          port: 8080
```

This is the form in ingress.md lockdown item 7 and gitops#245: a named namespace plus a pod selector, peer form (a). Envoy Gateway v1.10.1 sets `app.kubernetes.io/name=envoy` and `app.kubernetes.io/component=proxy` on proxy pods, and in `GatewayNamespace` mode adds `gateway.networking.k8s.io/gateway-name` ([resource.go](https://github.com/envoyproxy/gateway/blob/v1.10.1/internal/infrastructure/kubernetes/proxy/resource.go#L53-L59), [resource_provider.go](https://github.com/envoyproxy/gateway/blob/v1.10.1/internal/infrastructure/kubernetes/proxy/resource_provider.go#L289-L299), measured). If gitops#245 lands with a different proxy pod selector, use the same labels as #245.

Applicable admission constraints, all under `gitops/apps/gatekeeper-policies/base/constraints/` (measured). No Kyverno policy exists in the repo.

| Constraint | Requirement for games |
| --- | --- |
| `allowed-repos` | Image from `crspudossity.azurecr.io/` only |
| `container-resources` | CPU and memory requests and limits set |
| `disallowed-tags` | No `latest` tag |
| `block-persistent-disks` | No PVC, StatefulSet volume claims or persistent volume types |
| `block-load-balancer`, plus the NodePort and `externalIPs` constraint from gitops#245 | Service is ClusterIP; only `gateway/public-gateway` may be a LoadBalancer |
| `psp-allowed-users`, `psp-allow-privilege-escalation-container`, `psp-capabilities`, `psp-privileged-container`, `psp-host-filesystem`, `psp-host-namespace` | Non-root, no privilege escalation, all capabilities dropped, no host access |

`apps/gatekeeper-policies/overlays/aks-eastus2-01/enforcement-patch.yaml` sets the resource, tag and pod-security constraints to `warn`, and `block-load-balancer` and `block-persistent-disks` to `deny` (measured). Meet every constraint anyway; `scripts/check-gator.py` runs gator over every workload overlay.

## TLS and dependencies

1. gitops#245 lands the gateway NetworkPolicy and the HTTPRoute checks.
2. [gitops#246](https://github.com/spudossity/gitops/issues/246) exposes the Gateway. It must land, with Justin's approval to go public, before the games route is merged.
3. Switch `Certificate/public-tls` to Let's Encrypt production. No dedicated issue for this switch exists in spudossity (measured by searching the org's issues for Let's Encrypt production). Sub-issue 9 below creates it.

The switch adds `ClusterIssuer/letsencrypt` with server `https://acme-v02.api.letsencrypt.org/directory` and its own account Secret, keeps `letsencrypt-staging` as the available staging issuer, and changes only the `issuerRef` of `public-tls`. cert-manager reissues when the issuer changes (inferred); verify the served certificate chain with `curl` after the sync. The cert-manager blacklist requested on gitops#245 must be on both `agents` and `games` before production is enabled.

Let's Encrypt production rate limits are not an issue at this scale: there is one hostname and one certificate, renewed about every two months (inferred from [Let's Encrypt rate limits](https://letsencrypt.org/docs/rate-limits/)). The duplicate-certificate limit still applies to repeated cluster rebuilds, as ingress.md notes.

## Acceptance criteria

Parent: [spudossity/.github#66](https://github.com/spudossity/.github/issues/66).

| # | Acceptance criterion | Verified by |
| --- | --- | --- |
| AC1 | At least 1,000 unique-solution puzzles per 9×9 level, plus 500 Tiny and 1,000 Small, all precached on install with nothing fetched lazily, verified in airplane mode across every level. | Bank tests, offline E2E, live checks |
| AC2 | Chrome on macOS can install it (manifest scope /games/, 192/512 plus maskable icons, SW fetch handler) and it plays offline there, along with the iOS apple-touch meta. | Build manifest test, Chrome live check |
| AC3 | Fully offline play after one online visit, with updates applied on the next online launch. | Offline and update E2E, live checks |
| AC4 | CI checks that each puzzle in the bank has exactly one solution. | `games/sudoku` bank test |
| AC5 | CI checks that there are no duplicate givens. Exact duplicate `givens` strings fail; symmetric or relabeled variants are not canonicalized. | Bank test |
| AC6 | CI checks that there are exactly 1,000 puzzles per level in the initial bank, and any later bank has at least 1,000 per 9×9 level. | Bank test |
| AC7 | CI recomputes `grade(puzzle)` for every puzzle with the same logical solver that `nextStep` hints use, and each stored level equals the recomputed level. | Bank test |
| AC8 | The bank stores no solutions. The client computes a puzzle's solution once when the puzzle opens. | Bank test schema check, UI unit test |
| AC9 | In portrait at 375×667 and larger, the full grid, the on-screen number pad, notes and undo all fit with no scroll and no horizontal overflow. | Playwright 375×667 and 390×844 |
| AC10 | Controls are ≥44pt; board cells fill the width (about 41.7pt at 375pt). | Playwright, live iPhone check; accepted by Lead Engineer |
| AC11 | Safe-area insets are respected in standalone mode. | Viewport meta and CSS test, installed iPhone check |
| AC12 | In landscape and on desktop, the layout adapts (pad beside the grid). | Playwright landscape and desktop |
| AC13 | The hub is mobile-first: at 375×667 and 390×844 it shows a grid of large game tiles with no horizontal overflow, and every tile is at least 44×44 pt; desktop shows more columns. | Playwright |
| AC14 | Keyboard and mouse work on desktop: 1–9 enter a number, arrows move, Backspace clears, N toggles notes, and Ctrl/Cmd+Z undo. | Playwright desktop |
| AC15 | In the installed iPhone app, going from the hub to `/games/<id>/` and back stays inside the installed app and does not open Safari. | Live iPhone check |
| AC16 | Only `/games/sw.js` is registered, with scope `/games/`. Games ship no service worker or separate manifest. The worker does not handle requests outside `/games/`, and it deletes only caches named `games-*`. | Build test, E2E |
| AC17 | After a game is added to the catalog, one online visit to the hub warms it. With networking off, the new game then opens from the landing page. | Update E2E with a fixture game |
| AC18 | On the next online visit after a game is removed, the game's caches are deleted and it disappears from the listing; the other games keep their saved progress. The single worker removes the old release cache on activation. | Update E2E |
| AC19 | localStorage keys are prefixed `<gameId>:`. Resetting or removing one game touches only its own prefix. Removing a game purges that game's `<gameId>:` keys on the next hub launch. | Storage unit tests, update E2E |
| AC20 | The installed Games app must pick up updates and new games without a reinstall. | Update E2E, live v1 → v2 |
| AC21 | On each online launch, and on resume, it checks for a new version (an SW update check with a no-cache sw.js / version manifest). | E2E spy on `registration.update()`, container header test |
| AC22 | A new version downloads in the background, then shows an "Update ready, tap to refresh" prompt. It never auto-reloads mid-game. | Update E2E |
| AC23 | Saved progress survives updates. | Update E2E, live v1 → v2 |
| AC24 | The current version is visible on the hub (footer). | E2E, live v1 → v2 |
| AC25 | If the update is offline or fails, the current version keeps working. | Update E2E with a failing precache request |
| AC26 | An unknown, newer or corrupt storage record does not crash the app and does not overwrite the stored data. | Storage unit tests |
| AC27 | The rendered workload passes check-gator and gator: ACR image only, ClusterIP only, no persistent volumes, resource requests and limits, non-root, read-only root filesystem, and the restricted NetworkPolicy. | gitops CI |
| AC28 | `/games` redirects to `/games/`, and `/games/<id>` redirects to `/games/<id>/`. The route has no URL rewrite. `/` still returns 404. | Container test, live curl |
| AC29 | The public certificate for the hostname is issued by Let's Encrypt production and is trusted by the iPhone and Chrome before the app is installed. | Live curl and device checks |
| AC30 | Every artifact created by this feature is listed under Removal, and `git grep -i games` in gitops matches only the listed paths. | gitops `scripts/test_games_footprint.py` |
| AC31 | Removing one game leaves no files, catalog entry, build output, device cache or saved data for that game, and does not change gitops or other games. | Catalog build test, update E2E, QA |
| AC32 | After full removal, `argocd app list` shows no games Application, namespace `games-dev` is gone, and `git grep -i games` in gitops returns nothing. | QA |
| AC33 | nginx sends `Content-Security-Policy: default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'` on pages, assets, redirects and errors, with no `unsafe-inline` or `unsafe-eval`. The `/games/sw.js` response has no `Service-Worker-Allowed` header. | Container header test; Playwright checks for CSP violations |
| AC34 | Online, nginx returns 301 from `/games` to `/games/` and from `/games/<id>` to `/games/<id>/`. Offline, the service worker serves the cached game shell for a navigation to `/games/<id>`. `/games` is outside the worker scope and is never linked from the app. | Container test, offline Playwright test |
| AC35 | QA measures client solve time in Playwright WebKit at iPhone size (375×667), offline after loading the app, across all levels. The p95 time to compute a puzzle's solution is under 50 ms per puzzle. | WebKit performance test, QA |
| AC36 | The viewport can't be zoomed with a double-tap. | Playwright, live iPhone check |

AC1–AC3 follow the parent issue. AC2 uses the manifest scope `/games/` of the combined Games app; the parent issue originally named the single-game path.

Sub-issue acceptance criteria use these rows by copying the relevant text verbatim.

## Sub-issue split

Lead Engineer files these under the parent. One issue, one repo, one PR. Each is sized for a 15-minute Claude session unless noted.

| # | Repo | Title | File pointers | Acceptance (CI) | Blocked by |
| --- | --- | --- | --- | --- | --- |
| 1 | games | Scaffold monorepo and hub catalog UI | Root `package.json`, `tsconfig.json`, `scripts/build.ts`, `hub/games.json`, `hub/index.html`, `hub/src/main.ts` | `tsc`, Vitest and the build pass; the build emits one site under `/games/` from the catalog with `build.assetsInlineLimit: 0` and no inline scripts or styles; the build fails on a duplicate id or a catalog/folder mismatch; hub renders fixture tiles; AC13 | none; repo created by Lead Engineer |
| 2 | games | Single PWA manifest, service worker and updates | `hub/sw.ts`, `hub/src/pwa.ts`, `hub/public/`, `scripts/build.ts`, `e2e/` | Build test checks manifest, icons and Apple meta (AC2); every emitted file is in the precache list; Playwright with fixture games covers AC3, AC16–AC18, AC20–AC25 and AC34 offline navigation | 1 |
| 3 | games | Sudoku domain types, backtracking solver and singles-to-medium logical solver | `games/sudoku/src/types.ts`, `search.ts`, `logic.ts` | Unit tests for parsers, uniqueness (0, 1 and 2 solutions), and each implemented technique; `grade()` and `nextStep()` share the same trace | 1 |
| 4 | games | Sudoku Hard and Expert techniques | `games/sudoku/src/logic.ts` | Unit tests for naked and hidden triples, X-Wing, Swordfish and XY-Wing, and for the full grading ladder | 3 |
| 5 | games | Sudoku puzzle bank generator and committed bank | `games/sudoku/scripts/generate.ts`, `games/sudoku/src/puzzles.json` | Committed bank has 5,000 puzzles; CI runs AC4, AC5, AC6, AC7 and the storage part of AC8 | 4 |
| 6 | games | Sudoku UI, learner features and storage; add catalog entry | `games/sudoku/index.html`, `games/sudoku/src/game.ts`, `storage.ts`, `ui.ts`, one line in `hub/games.json` | Vitest covers notes, conflicts toggle, hints, undo/redo and storage (AC19, AC26); Playwright at 375×667, 390×844, landscape and 1280×800 covers AC9–AC12, AC14 and AC36; WebKit solve-time test covers AC35; Playwright asserts controls are ≥44pt and board cells are ≥ `floor(viewportWidth/9)` minus padding; offline E2E covers AC1 | 2, 5 |
| 7 | infra | OIDC identity for `spudossity/games` image pushes | New `infra/live/dev/games-identity/terragrunt.hcl`, new `infra/live/_envcommon/games-identity.hcl` | `tofu-verify` passes; plan creates `id-games-dev` with `AcrPush` and exactly one federated subject, `repo:spudossity@370419483/games@<games-repo-id>:environment:dev`, using the numeric IDs read after repo creation; a negative check rejects a name-only subject; the repo uses GitHub's default immutable subject settings, and its `dev` environment allows deployments only from `main` | repo created |
| 8 | games | Dockerfile, CI, release-please and ACR push | `Dockerfile`, `nginx/`, `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `release-please-config.json`, `.release-please-manifest.json`, `renovate.json` | PR CI runs type checks, unit tests, Playwright and a container build without pushing; container test checks non-root user, read-only root FS, port 8080, AC21 headers, the exact `Content-Security-Policy` of AC33 on index, assets, redirects and 404s, absence of `Service-Worker-Allowed` on `/games/sw.js`, and AC28/AC34 redirects; all actions SHA-pinned; release publishes `apps/games:X.Y.Z` | 1; first release after 6 and 7 |
| 9 | gitops | Let's Encrypt production issuer for the public certificate | `apps/cert-manager/overlays/aks-eastus2-01/`, `scripts/test_cert_manager.py` | Render shows `ClusterIssuer/letsencrypt` with the production server and `Certificate/public-tls` using it; `letsencrypt-staging` remains; after sync, the served certificate is trusted (AC29) | gitops#245, gitops#246 |
| 10a | gitops | Games domain projects and admission checks | New `clusters/aks-eastus2-01/platform/projects/games.yaml`; `DOMAIN_CLUSTER_RESOURCES` in `scripts/validate-applications.py`; destination in `domain-namespaces.yaml`; `https` selector in `apps/gateway/overlays/aks-eastus2-01/gateway.yaml` (the `https` listener is restored by gitops#246, ingress row 6; do not change its selector before then); no-rewrite exception in `scripts/check-gator.py`; `scripts/test_gateway.py`, `scripts/test_check_gator.py`, `scripts/test_projects.py`, `scripts/test_validate_applications.py` (expect the new domain project); new `scripts/test_games_footprint.py` | Validator, check-gator and gator pass with no `games-dev` namespace or workload; fixture tests accept the games route without rewrite and reject a games rewrite and another app without rewrite; games project permissions are tested; footprint test and all script unit tests pass (AC30). Post-merge: `projects` and `gateway` Applications are Synced | gitops#245, gitops#246 |
| 10b | gitops | Games namespace and private workload | New `clusters/aks-eastus2-01/dev/namespaces/games-dev.yaml` and its one line in that directory's `kustomization.yaml`; new `clusters/aks-eastus2-01/dev/apps/games.yaml`; new `workloads/games/` without the HTTPRoute; one gateway egress peer in `apps/gateway/base/networkpolicy.yaml`; `scripts/test_validate_applications.py` (include both domains and ApplicationSets, and update namespace counts) | Validator, all script unit tests, check-gator and gator pass (AC27); render shows one Application `dev-games`, the namespace with quota and LimitRange, and no HTTPRoute. Post-merge: `dev-games` is Synced/Healthy | 10a, 8 (first image published) |
| 10c | gitops | Expose games HTTPRoute | New `workloads/games/overlays/aks-eastus2-01/dev/httproute.yaml` and its kustomization entry | Validator, script unit tests, check-gator and gator pass; rendered route is `PathPrefix /games/` with `spudossity.io/expose: "true"`, the three response headers and no URL rewrite. Post-merge: `/games/` responds over trusted HTTPS | 10b, 9, gitops#246 |
| 11 | docs | Document the games area in the architecture overview | `architecture/overview.md`, `architecture/designs/ingress.md` (cross-reference for the route exception), `architecture/designs/domain-boundaries.md` (games domain), README repository map | docs CI passes; overview links to this design and describes the `games` domain | 10c |

Notes on sizing and ordering:

- Rows 10a–10c split the gitops work into three PRs, each estimated under 15 minutes (guess). Wait for each PR's Argo CD sync before merging the next. A namespace requires its workload's `domain.json` (`scripts/validate-applications.py:400-403`), and every `domain.json` requires its namespace (`:422-426`) and exactly one ApplicationSet (`:586-591`). So the namespace and workload must land together in 10b. 10a creates only the domain projects and checks, which the validator allows without a namespace: `check_domain_projects()` iterates only over domains declared by workloads (`:506-508`). The ApplicationSet could also land in 10a if it already lists the final `workloads/games/overlays/aks-eastus2-01/dev` path, because the validator skips a listed app whose domain does not exist yet (`:558-560`). It stays in 10b to keep 10a smaller. An ApplicationSet that scans workloads must include at least one directory (`:575-578`). 10c adds public exposure after production TLS. Creating the projects first also avoids the sync race in gitops#258 (inferred). The namespace, boundary and ApplicationSet checks were run against gitops `b016313` with simulated files for each stage and reported no errors (measured locally; namespace rendering was not run).
- If row 6 proves too large, split storage and the game reducer from the DOM UI into two games PRs.
- The generator in row 5 runs once locally and commits its output. CI verifies the committed bank and does not regenerate it.
- The hub PR (row 1) and the Sudoku PRs are separate. Sudoku adds itself to the catalog in row 6.

## Verification plan

CI, in addition to the sub-issue checks:

- Vitest: solver and grading tests; reducer tests for entering, clearing, notes, erase, hints, undo and redo; storage migration and read-only cases; catalog validation.
- Bank test: AC4–AC8. A negative unit test proves the duplicate and uniqueness checks fail on a duplicate entry and on an empty grid.
- Offline Playwright test, in Chromium and WebKit: load `/games/`, wait until the service worker is active, and set the context offline. Confirm the cache contains every file in `dist/`. For every level, iterate through every page of the puzzle picker and confirm all 1,000 puzzle entries are present, then start the first, middle and last puzzle from the UI. Add a Vitest test that opens every puzzle in the bank through the same game-start function the UI uses, with network access disabled. The E2E test fails if any request during offline play goes to the network.
- Layout Playwright tests at 375×667 (WebKit), 390×844 (WebKit), 667×375 landscape and 1280×800 desktop (Chromium): assert no horizontal scroll, the whole board inside the viewport without scrolling, and tap-target sizes: controls, including hub tiles, are ≥44pt, and board cells are ≥ `floor(viewportWidth/9)` minus padding. Check `touch-action` and the viewport meta tag.
- Container header test: run the built image and request `/games/`, `/games/sudoku/`, `/games/sw.js`, `/games/manifest.webmanifest`, a hashed asset, the redirects from `/games` and `/games/sudoku`, and an unknown path. Every response has exactly one `Content-Security-Policy` header equal to AC33, and the cache headers listed under Updates. The response for `/games/sw.js` has no `Service-Worker-Allowed` header.
- Navigation without trailing slash: the container test checks nginx returns 301 online for `/games` and `/games/sudoku`. Offline Playwright navigates to `/games/sudoku` and confirms the cached Sudoku shell loads with its assets, and confirms that no app link points to `/games` without the trailing slash.
- CSP: Playwright serves the built site through the nginx container, or adds the same CSP header to responses, and listens for `securitypolicyviolation` events while loading the hub and Sudoku, registering the worker and playing offline. The test fails on any violation.
- Solve time (AC35): in Playwright WebKit at 375×667, run the production solver bundle in a test page in an offline context, with the same CSP, and time the client solve for at least 100 puzzles from each level. Record median, p95 and maximum; fail if p95 is 50 ms or more. Do not add a public debug API to the app for this test.
- Update E2E: serve build v1, install, save progress, serve v2 with an added fixture game, and check the prompt and footer version. Repeat with a v3 that removes the fixture game. Repeat with precache requests failing.

Live checks, on a weekday after row 10c syncs:

1. `curl -I https://<hostname>/games` returns 301 to `/games/`; `curl -I https://<hostname>/games/` returns 200 with a trusted certificate, the three response headers and the `Content-Security-Policy` from AC33; `curl -I https://<hostname>/` returns 404.
2. `kubectl -n games-dev get deploy,svc,networkpolicy,httproute` shows the expected objects, and the HTTPRoute is Accepted.
3. **iPhone:** open `/games/` in Safari, wait for ready-for-offline, and use Share → Add to Home Screen. Open the installed app online and wait until it reports ready. Turn on airplane mode. From the hub, open Sudoku, check that every level lists its puzzles, and play one random puzzle from each of the five levels to completion. Return to the hub without leaving the app. Close and reopen the app in airplane mode and confirm progress remains. Check safe areas in the installed app.
4. **Mac:** open `/games/` in Chrome and install it from the install icon in the address bar; check that Lighthouse reports the app installable. Launch the installed app, turn off Wi-Fi, and repeat the offline play: one random puzzle from each level to completion.
5. **Update v1 → v2, installed app:** on each device, deploy a newer release that adds a game or changes one, launch online once, and confirm the "Update ready, tap to refresh" prompt. Accept it on one device and use a cold relaunch on the other. Confirm the footer version changed, the new game appears, and saved progress is kept. Go offline and play again.

## Failure model

| Failure | Detection | Handling |
| --- | --- | --- |
| First visit while the cluster is down | Page does not load | Retry on a weekday; nothing can be installed yet |
| Precache fails on first visit | Service worker install fails | Hub shows that offline use is not ready; retry on next load |
| Update check or precache fails | `update()` rejects or install fails | Keep serving the current version |
| Cluster stopped after install | Service worker serves cache | No visible change |
| localStorage quota exceeded | Write throws | Keep playing in memory and show a message |
| Unknown or newer storage schema | Migration function | Read-only for that key; no wipe |
| Browser evicts site data | Next launch finds no cache | Reopen online on a weekday to reinstall the cache |
| Project sync races the child app ([gitops#258](https://github.com/spudossity/gitops/issues/258)) | Argo CD permission-denied sync error | Existing retries recover; confirm Synced/Healthy after merge |

## Security and identity

- The app is public and unauthenticated, like any exposed static site. It collects no user data and makes no third-party requests.
- The pod has no Kubernetes API token, no secrets and no egress.
- Only the `dev` environment of `spudossity/games`, identified by the immutable owner and repository IDs, can assume `id-games-dev`. Its `AcrPush` role is scoped to the registry, as for agent-framework, so it can push to any repository in `crspudossity`.
- All games share one origin and one service worker. This is acceptable because all games ship from the same repository and release.
- AppProject `games` can deploy only into `games-dev` and cannot edit its own quota or request certificates.

## Observability

No new metrics or exporters, since the pod has no egress. nginx logs to stdout. The existing Argo CD health alerts apply through the Application label `spudossity.io/alerts: enabled`.

## Rollout and rollback

Rollout follows the sub-issue order. Publish the first games release only after Sudoku is included.

Rollback, scoped to games:

1. **Bad release:** open a gitops PR that sets the previous `X.Y.Z` image tag in `workloads/games/overlays/aks-eastus2-01/dev/kustomization.yaml`, or revert the Renovate bump. Argo CD syncs it. Installed apps pick up the previous version as a normal update on their next online launch. Also revert the bad change in `spudossity/games` or publish a fixed release, so Renovate does not bump forward to the same bad version again.
2. **Bad exposure:** remove `workloads/games/overlays/aks-eastus2-01/dev/httproute.yaml` and its kustomization entry in a gitops PR. The app is no longer public; installed copies keep working offline.
3. **Whole feature:** follow Removal below.

Rollback of a release affects the hub and every game together. Keep storage migrations backward compatible where practical; an older app that meets a newer schema leaves that data untouched.

Do not roll back the Let's Encrypt production issuer as part of a games rollback. It is shared with the ingress.

## Removal

### Footprint

| Where | Artifact |
| --- | --- |
| GitHub | Repository `spudossity/games`, including its `dev` environment and shared release-secret access |
| ACR | Repository `apps/games` in `crspudossity` |
| infra | `infra/live/dev/games-identity/`, `infra/live/_envcommon/games-identity.hcl`, Azure identity `id-games-dev` and its federated credential and role assignment |
| gitops, owned | `workloads/games/` (including the HTTPRoute and NetworkPolicy), `clusters/aks-eastus2-01/dev/apps/games.yaml`, `clusters/aks-eastus2-01/dev/namespaces/games-dev.yaml` (Namespace, ResourceQuota, LimitRange), `clusters/aks-eastus2-01/platform/projects/games.yaml`, `scripts/test_games_footprint.py` |
| gitops, shared line | `apps/gateway/overlays/aks-eastus2-01/gateway.yaml`: `values: [agents, games]` |
| gitops, shared line | `apps/gateway/base/networkpolicy.yaml`: one egress peer to `games-dev` on TCP 8080 |
| gitops, shared line | `clusters/aks-eastus2-01/platform/projects/domain-namespaces.yaml`: destination `games-dev` and its server line |
| gitops, shared line | `clusters/aks-eastus2-01/dev/namespaces/kustomization.yaml`: `- games-dev.yaml` |
| gitops, shared line | `scripts/validate-applications.py`: `"games": []` in `DOMAIN_CLUSTER_RESOURCES` |
| gitops, shared edit | `scripts/check-gator.py`: the no-rewrite exception for the `games` route |
| gitops, shared edit | `scripts/test_gateway.py` and `scripts/test_check_gator.py`: games admission and route-exception assertions; `scripts/test_projects.py`: games project assertions; `scripts/test_validate_applications.py`: multi-domain and namespace test changes |
| docs | `architecture/designs/games.md` and the overview, README, ingress and domain-boundaries updates from row 11 |
| Shared, retained | Let's Encrypt production ClusterIssuer `letsencrypt` and the `public-tls` switch. This belongs to ingress and **stays** when games is removed |
| Devices | Installed app, Cache Storage and localStorage on each iPhone and Mac |

`scripts/test_games_footprint.py` runs under the existing CI step `python -m unittest discover -s scripts -p 'test_*.py' -v`. It asserts that every path printed by `git grep -il games` is in the gitops list above, and separately that every reference to `sudoku` is absent from gitops. After full removal, a QA check runs the same grep and expects no output.

### (a) Remove one game

1. In one `spudossity/games` PR, delete `games/<id>/` and delete that game's single line from `hub/games.json`. Delete any E2E test that belongs only to that game.
2. Merge and publish a normal release. Renovate bumps the single image in gitops.
3. The new service worker precaches the new site, which no longer contains the game, and deletes the old `games-*` cache when it activates. On the next hub launch, the hub deletes localStorage keys prefixed `<id>:`.

No gitops file, shared gateway line, namespace or ACR repository changes, because all games share one image. Older image tags in `apps/games` still contain the removed game until those tags are deleted or expire.

### (b) Remove everything

This removes the hub and every game.

1. **gitops, one PR:** open one removal PR that deletes every owned gitops file above and restores every shared line. Delete the ApplicationSet together with the workload directory. To remove in stages instead, revert 10c first, then 10b, then 10a; wait for Argo CD to sync between stages.
2. Wait for Argo CD to prune Application `dev-games` and its workload. The ApplicationSet and generated Application use the Argo CD resources finalizer so deletion cascades.
3. **Retained namespace and project:** `dev-namespaces` disables pruning, and the existing namespace and AppProject convention uses `Prune=false` (`clusters/aks-eastus2-01/dev/apps/namespaces.yaml`, measured). Therefore the revert alone leaves `Namespace/games-dev` and `AppProject/games` in the cluster. With Justin's explicit yes, an operator runs `kubectl delete namespace games-dev` and `kubectl -n argocd delete appproject games`, in that order. Accepted: full removal needs a manual delete of the `games-dev` namespace and the `games` AppProject, with Justin's yes at removal time.
4. **infra, one PR:** destroy and remove the `games-identity` unit, with Justin's explicit yes.
5. **ACR:** delete the `apps/games` repository: `az acr repository delete --name crspudossity --repository apps/games --yes`. Needs Justin's explicit yes.
6. **GitHub:** archive or delete `spudossity/games`. Needs Justin's explicit yes.
7. **docs, one PR:** mark `architecture/designs/games.md` Superseded, or delete it, and remove the games sections from the overview and related docs.
8. **Devices:** on iPhone, touch and hold the Games icon and remove it from the Home Screen, deleting the app. On the Mac, open the Games app in Chrome and choose Uninstall Games from the app menu.
9. **QA:** run `argocd app list` and confirm no games Application or generated app remains; confirm `kubectl get namespace games-dev` returns NotFound; confirm `git grep -i games` in gitops returns nothing.

## Justin's steps

- Approve going public through gitops#246.
- First open and install the app on the iPhone and the Mac on a weekday while the cluster is up, then open each installed copy once online.
- Explicitly approve deletion of the namespace, infra identity, ACR repository and GitHub repository if the feature is removed.

## Open questions

- None blocking. The exact proxy pod labels will be rechecked against gitops#245 when it lands.

## Addendum: puzzle IDs and solved tracking (2027-01-01)

Justin wants every Sudoku puzzle to have a visible id, like FreeCell game numbers, so he can type an id to replay that exact puzzle and track which puzzles he has beaten.

**PuzzleId.** One level letter, a hyphen, and a 4-digit index within that level, for example `M-0421`. Letters: Beginner `B`, Easy `E`, Medium `M`, Hard `H`, Expert `X`. The letters are unique; Expert uses `X` because `E` is Easy.

```ts
type Level = "tiny" | "small" | "beginner" | "easy" | "medium" | "hard" | "expert";
type PuzzleId = string & { readonly __brand: "PuzzleId" };
function parsePuzzleId(input: string): PuzzleId | null;
```

`parsePuzzleId` trims, uppercases, matches `^[TSBEMHX]-\d{4}$`, and requires that the id exists in the bank. It is the only way in from the URL or from text input.

**Stored id.** Each bank entry stores its id explicitly: `{id: PuzzleId, level: Level, givens: string}`. The id is never derived from array position. The bank is append-only per level: an existing id never changes its givens or level, and ids are never removed or reused. A new puzzle gets the next unused index for its level.

The append-only check is a Vitest test, with no workflow change. It compares `games/sudoku/src/puzzles.json` with the committed snapshot `games/sudoku/puzzles/bank.snapshot.json`, which maps id to `{level, givens}`. It fails if a snapshot id is missing or if its level or givens changed. New ids are allowed. The snapshot is updated only by appending.

**Play by id.** The id is shown during play. A "Play by ID" input shows an inline error for an unknown or malformed id and never crashes. The URL is `/games/sudoku/#/play/<id>`, and it works offline because the bank is precached. New game at a level defaults to an unsolved puzzle at that level.

**Progress.** localStorage key `sudoku:progress`:

```ts
{ schemaVersion: 1, solved: Record<PuzzleId, { firstSolvedAt: string /* ISO */, bestTimeMs: number, solveCount: number }> }
```

A solve is recorded only when the board is fully correct. There is no "show solution" feature; if one is added, using it must not record a solve. Replaying a solved puzzle keeps it solved, increments `solveCount`, and sets `bestTimeMs` to the minimum. Restart resets the board, keeps the id, and does not change progress. The in-progress save stays `sudoku:puzzle:<id>`.

**Picker.** A checkmark marks each solved id. Each level shows a solved count, for example `312 / 1000`.

| AC | Requirement | Check |
| --- | --- | --- |
| AC37 | The same id always gives identical givens. | Bank and UI test |
| AC38 | An unknown or malformed id shows an inline error and never crashes. | UI test |
| AC39 | Solve once: `solveCount` is 1. Replay of a solved puzzle stays solved, increments `solveCount`, and keeps `bestTimeMs` as the minimum. | Storage unit test |
| AC40 | Progress survives an app update, including a `schemaVersion` migration. | Storage migration test |
| AC41 | The solved checkmark and the per-level counts are correct. | UI test |
| AC42 | Play by id, checkmarks, and counts work offline. | Offline E2E |
| AC43 | The Vitest append-only check fails if a snapshot id is missing or if its level or givens changed. New ids pass. | `games/sudoku/tests/bank.test.ts` |

## Addendum: small-grid levels (2027-01-01)

Beginner is still too hard for some new players, so two smaller levels come before it. Paths below are in spudossity/games, checked at `79aaadb`.

**Levels and ids.** Display order in the hub and the level picker: Tiny 4×4, Small 6×6, Beginner, Easy, Medium, Hard, Expert.

| Level | Label | Id letter | Grid | Box (rows × cols) | Digits | Bank | Given band |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `tiny` | Tiny 4×4 | `T` | 4×4 | 2 × 2 | 1–4 | 500 | 8–10 of 16 |
| `small` | Small 6×6 | `S` | 6×6 | 2 × 3 | 1–6 | 1,000 | 18–22 of 36 |
| `beginner`, `easy`, `medium`, `hard`, `expert` | unchanged | `B`, `E`, `M`, `H`, `X` | 9×9 | 3 × 3 | 1–9 | 1,000 each | unchanged |

Update `Level`, `parseLevel` and `parsePuzzleIdFormat` in `games/sudoku/src/types.ts`, and `LEVELS`, `LEVEL_LETTER` and `LEVEL_LABEL` in `games/sudoku/src/bank.ts`. Reuse these constants in `games/sudoku/scripts/generate.ts`, which currently declares its own. `parsePuzzleId` in `bank.ts` remains the only entry from URL or text: it trims and uppercases as today, requires `^[TSBEMHX]-\d{4}$`, and requires the id to exist in the bank. Update the unknown-id message in `games/sudoku/src/ui.ts` to list T, S, B, E, M, H or X.

**Shape.** Add to `types.ts`:

```ts
type Shape = { size: 4 | 6 | 9; boxRows: number; boxCols: number };
const SHAPES: Record<Level, Shape> = {
  tiny:     { size: 4, boxRows: 2, boxCols: 2 },
  small:    { size: 6, boxRows: 2, boxCols: 3 },
  beginner: { size: 9, boxRows: 3, boxCols: 3 },
  easy:     { size: 9, boxRows: 3, boxCols: 3 },
  medium:   { size: 9, boxRows: 3, boxCols: 3 },
  hard:     { size: 9, boxRows: 3, boxCols: 3 },
  expert:   { size: 9, boxRows: 3, boxCols: 3 },
};
```

`Puzzle` stays `{id, level, givens, techniques}`. The shape comes from `SHAPES[puzzle.level]`. `givens` is a row-major string of length `size²`, with `0` for blanks, as `givensFromGrid` writes today; `parseGivenString` accepts only `0` and `1..size`.

Pass `Shape` to parsing and validation (`types.ts`, `games/sudoku/src/bank.ts`), counting and solving (`games/sudoku/src/search.ts`), units, peers, candidates, hints and grading (`games/sudoku/src/logic.ts`), entry and cell-state checks (`games/sudoku/src/game.ts`), saved-cell validation (`games/sudoku/src/storage.ts`), and board, notes and pad rendering (`ui.ts`). Replace the duplicate peer tables in `logic.ts` and `game.ts` with units derived once per `Shape`. There are no 4×4 or 6×6 rendering, solving or generation branches. An omitted `Shape` defaults to the 9×9 shape so existing 9×9 callers and tests keep working; code that has a puzzle always passes that puzzle's shape.

`grade()` currently infers the level from the givens alone. Give it the shape, and keep a data table of singles-only levels: Tiny and Small are graded as that level only when the puzzle has one solution, the given count is in its band, and every step is a naked or hidden single. Otherwise grading returns `unsolved`. The 9×9 ladder is unchanged. `games/sudoku/tests/bank.test.ts` asserts for every entry that `givens.length === size²` and every digit is in range for its level.

**Generator.** Parametrize the existing seeded generator in `scripts/generate.ts` by `Shape`. Build a random full grid, choose a target within the band, and remove cells only while `countSolutions` (capped at 2) returns exactly 1. Reject and retry any puzzle outside the band or not solvable by naked and hidden singles alone. Deduplicate by givens string, including against the existing bank.

The current generator returns `LEVELS.flatMap(...)` and uses one `perLevel` total. Change it to use per-level targets and to write the existing entries first, in their original order, followed by the new entries. The serialized B/E/M/H/X entries in `games/sudoku/src/puzzles.json` and `games/sudoku/puzzles/bank.snapshot.json` stay byte-identical. Only display order puts Tiny and Small first. New ids take the next free index for their letter (T-0001 onward, S-0001 onward). The snapshot only gains ids. No workflow change: the Vitest snapshot test remains the append-only check.

**Measured feasibility.** A throwaway Python script with the same algorithm generated every requested puzzle at seed 20270101: 500 distinct Tiny and 1,000 distinct Small, each with a unique solution, within its band, and solvable by singles. All 1,500 attempts succeeded. It took 0.06 s for Tiny and 0.685 s for Small (0.745 s total). Serialized in the current format, the new puzzles add 154,500 bytes to `puzzles.json` (Tiny 44,500, Small 110,000) and 24,077 gzip bytes to that file (Tiny 5,093, Small 18,946; gzip level 9, measured as the increase over the current file). The snapshot adds 108,000 bytes, 23,612 gzip bytes. Both proposed counts stand, and the bank remains fully precached.

**Storage.** Keep `schemaVersion: 1`. `sudoku:progress.solved` is keyed by PuzzleId, so T-/S- solves add keys. `games/sudoku/src/storage.ts` stores `sudoku:puzzle:<id>` as `state.cells`, an array of `PlayerCell` values with notes, plus undo and redo moves; it does not store a givens string. Keep that existing record and make the array length `size²`, derived from the saved id's letter through the level letter map. Validate cell indexes, digits, notes and move indexes against the same shape. No migration is needed because every existing 9×9 record already satisfies these checks and is read back unchanged. Per-level counts already come from `solvedCount` in `ui.ts` over `BY_LEVEL`; they now cover all seven levels. The bank and app ship in one precached release, so old clients never see the new ids. A rollback to an older release could still read T-/S- progress; that client treats unknown ids as a read-only record and does not overwrite it.

**UI and layout.** `ui.ts` and `games/sudoku/src/sudoku.css` set the board grid, outer cell borders and box borders from `Shape`: right box border when `(col + 1) % boxCols === 0`, bottom box border when `(row + 1) % boxRows === 0`, excluding the board's outer edges. Cells divide the board width equally. At 375 pt, 4×4 cells are about 94 pt (2.25× a 9×9 cell) and 6×6 cells about 62 pt. Set digit and notes font sizes in proportion to cell size. The number pad, pencil notes and keyboard accept only 1..`size`; the pad and notes use `boxCols` columns and `boxRows` rows. Every control stays at least 44×44 pt, keeping the existing accepted exception for 9×9 board cells. Arrow-key movement uses `size`.

The hub tile currently shows only a name and icon. Add an optional `levels?: readonly string[]` to `CatalogEntry` in `hub/src/catalog.ts`, list the seven labels in `hub/games.json`, and render that list in `hub/src/hub.ts`. The hub still reads only the catalog.

**Default.** Keep `pickerLevel = "beginner"` in `ui.ts`. Neither the hub nor Sudoku has a suggested-for-new-players hint, so none changes.

**Acceptance criteria.**

| AC | Requirement | Test |
| --- | --- | --- |
| AC44 | Ids parse strictly: T and S are accepted only for ids in the bank; malformed and unknown ids are rejected. | `games/sudoku/tests/game.test.ts`: `AC44 small-grid ids parse strictly` |
| AC45 | The original bank and its snapshot entries are unchanged, and the snapshot contains every old id. | `games/sudoku/tests/bank.test.ts`: `AC45 original bank and snapshot are unchanged` (original 5,000 serialized entries, pinned by SHA-256, in addition to the existing append-only tests) |
| AC46 | Every Tiny and Small puzzle has exactly one solution. | `games/sudoku/tests/bank.test.ts`: `AC46 small-grid puzzles have one solution` |
| AC47 | Tiny has 8–10 givens and Small has 18–22; every entry has length size² and digits in range. | `games/sudoku/tests/bank.test.ts`: `AC47 small-grid givens are within the band` |
| AC48 | Every Tiny and Small puzzle is solvable with naked and hidden singles only. | `games/sudoku/tests/bank.test.ts`: `AC48 small-grid puzzles are solvable by singles` |
| AC49 | The solver and grader give correct results on 4×4 and 6×6, including conflicting and multiple-solution grids. | `games/sudoku/tests/logic.test.ts`: `AC49 solver and grader handle 4x4 and 6x6` |
| AC50 | The pad shows exactly 1..size for each level. | `games/sudoku/tests/ui.test.ts`: `AC50 pad shows digits 1 through size` |
| AC51 | The board renders box borders from Shape. | `games/sudoku/tests/ui.test.ts`: `AC51 board renders box borders from shape` |
| AC52 | Progress counts include Tiny and Small, and saved games resume for both. | `games/sudoku/tests/ui.test.ts`: `AC52 progress counts include tiny and small` |
| AC53 | The hub and picker show the same level order, and play by id works offline for T- and S-. | `e2e/small-sudoku.spec.ts`: `AC53 hub and picker order and offline play by small-grid id` |
| AC54 | At 375 pt width, Tiny and Small cells are at least 44 pt and the page has no overflow. | `e2e/small-sudoku.spec.ts`: `AC54 small-grid layout at 375pt` |
| AC55 | Existing 9×9 tests are unchanged and passing. | `games/sudoku/tests/logic.test.ts`: `AC55 existing 9x9 behavior is unchanged`, plus the existing 9×9 suite |

Some existing tests iterate the whole bank or count the whole bank: `tests/bank.test.ts` and `tests/game.test.ts` under `games/sudoku/`, and the level count in `e2e/sudoku.spec.ts`. In those tests, keep the existing assertions on the original 9×9 entries and update only the whole-bank counts and the parser loops needed to read mixed entries. Do not change tests that describe 9×9 play.

**Implementation rows.** One repo (spudossity/games) and one PR per row, each about 15 minutes.

| Row | Work | Depends on |
| --- | --- | --- |
| r1 | Add Shape and generalize `types.ts`, `search.ts`, `logic.ts`, `game.ts` and `bank.ts`. Tests: AC49, AC55. Keep the committed bank unchanged. | none |
| r2 | Generalize `scripts/generate.ts`; append 500 Tiny and 1,000 Small puzzles and snapshot entries. Tests: AC44–AC48. | r1 |
| r3 | Board, pad and layout; `storage.ts` validation; picker and hub order; progress counts. Tests: AC50–AC54. | r2 |

Do not release r2 before r3 merges, because the pre-r3 UI can only render 9×9 boards. No r4: the measured generation time and added size are small.
