# Dependency Steward

This document describes the Dependency Steward as shipped in [agent-framework v0.4.0](https://github.com/spudossity/agent-framework/releases/tag/v0.4.0). The source is in [`src/DependencySteward/`](https://github.com/spudossity/agent-framework/tree/v0.4.0/src/DependencySteward). In dev, one replica runs in the `dependency-steward-dev` namespace on `aks-eastus2-01`.

## Purpose

The steward runs two skills without calling an LLM:

- **`triage_renovate_prs`** reads open pull requests by `spudossity-renovate[bot]`, looks up OSV vulnerabilities for the new versions (except Docker images), and posts a risk note as a comment. Optional input: `repos`, a list of repositories, and `dry_run`, which returns the notes without posting. Without `repos`, it checks every repository the steward's GitHub App is installed on. A string is rejected as input.
- **`check_acr_mirrors`** reads `mirror/images.yaml` in `spudossity/gitops`, compares the source and target tag of each ACR mirror entry, and reports the first open Renovate PR that changes that entry. It reads the file only; it does not query ACR or post comments.

It is triggered in two ways:

- **On demand over A2A.** The orchestrator or another caller sends `tasks/send` to `POST /a2a`. This starts `StewardRunWorkflow`, registered in Temporal as `AgentRunWorkflow`, which runs one skill. The workflow ID is `agent:dependency-steward:{taskId}`.
- **On a Temporal Schedule.** The steward creates and maintains its own schedule, which replaces the earlier trigger CronJob and does not go through the orchestrator.

Both paths run on Temporal task queue `agent.dependency-steward`. The steward connects to Temporal without setting a namespace, so it uses `default`. It calls its tools through McpGateway with a projected ServiceAccount token (audience `mcp-gateway`). McpGateway holds the GitHub App credentials, synced from Key Vault into the `mcp-gateway-dependency-steward-app` secret, and reaches `https://api.github.com` and `https://api.osv.dev`.

```mermaid
flowchart LR
    O[orchestrator] -->|A2A| W[dependency-steward]
    W -->|reconcile| T[Temporal]
    T -->|workflows| W
    W -->|MCP tools| M[McpGateway]
    M --> GH[GitHub]
    M --> OSV[OSV]
```

The steward is read-and-comment only. Both its own tool policy and the gateway policy allow five tools: `github_list_renovate_prs`, `github_get_pr`, `github_get_file`, `osv_query`, and `github_comment_pr`. The `spudossity-dependency-steward` GitHub App has contents read, metadata read, and pull requests write permissions.

The steward's [NetworkPolicy](https://github.com/spudossity/gitops/blob/71a2fe79fcc605620728d8788345dd44ef2d11c4/workloads/dependency-steward/base/networkpolicy.yaml) allows ingress on port 8080 from `orchestrator-dev` and `agent-registry-dev`. Egress is limited to DNS, McpGateway, Temporal (7233), and the OpenTelemetry collector (4317).

## Self-Scheduling

The schedule ID is `dependency-steward-schedule` (`StewardSchedule.cs`).

| Setting | Value |
| --- | --- |
| Interval | `STEWARD_SCHEDULE_INTERVAL_MINUTES`, default 180, with no offset or jitter |
| Creation | Starts one run immediately, unpaused |
| Overlap | `Skip`: if a run from this schedule is still active, the new tick is dropped |
| Catch-up window | 5 minutes |
| Pause on failure | `false` |
| Workflow | `StewardScheduledRunWorkflow`, base ID `agent:dependency-steward:scheduled` |
| Search attributes | `AgentName = dependency-steward`, `SkillId = scheduled_run` |
| Execution timeout | 90 minutes |

`StewardScheduleService` reconciles the schedule at startup and then 60 seconds after each successful reconciliation. It is a .NET `BackgroundService`, not a Temporal workflow. If the schedule is missing, it creates it. If the schedule differs from the configured definition, it updates it. If it matches, it writes nothing. An update preserves the existing schedule state, so a manual pause survives reconciliation, interval changes, and steward restarts.

When reconciliation fails, the service retries with backoff starting at 1 second and doubling to a maximum of 60 seconds. Each schedule RPC has a 10 second timeout. On-demand A2A runs are not covered by the schedule's overlap policy and can run alongside a scheduled run.

`StewardScheduledRunWorkflow` runs `triage_renovate_prs` and then `check_acr_mirrors` through the existing `RunStewardSkillActivity`, with empty object input, so it triages all installed repositories and posts comments. If one skill fails, the other still runs; the workflow then fails with the names of the failed skills. Cancellation stops the workflow. If both succeed, it returns both results. Scheduled runs are visible in Temporal, not through A2A `tasks/get`.

Temporal runs `start-dev` with no persistent storage. When Temporal, the cluster, or AKS restarts, Temporal loses the schedule, its history, any pause, and in-flight runs. The steward recreates the unpaused schedule and starts one run, without needing a steward restart. Restarting only the steward leaves an existing schedule as it is and starts no run.

## Worker Lifecycle

`StewardTemporalWorkerService` wraps the inner Temporal worker. Before starting a worker, it checks Temporal with a 10 second connection timeout. If the connection fails, or the inner worker exits, it retries indefinitely with backoff starting at 1 second and doubling to 60 seconds. Each attempt creates a fresh inner worker. The backoff resets to 1 second when a worker ran for at least 60 seconds. The pod stays up while Temporal is down.

There is never more than one inner worker in the process. The wrapper stops the old worker and waits for its execution to finish, with a 10 second stop timeout, before starting a replacement.

- **Replacement path:** if the old worker has not stopped within 10 seconds, the wrapper logs an error and throws without starting another worker. The host faults and exits, and Kubernetes restarts the pod.
- **Host shutdown:** pending retries are canceled and the inner worker is stopped. If it has not stopped within 10 seconds, the wrapper logs a warning, starts no other worker, and lets the host exit normally.

Both workflows share the same activity options: 10 minute StartToClose timeout, 60 second HeartbeatTimeout, and at most 3 attempts. The activity heartbeats when it starts and every 15 seconds after that, from a separate timer. Unknown skills, invalid input, and invalid mirror configuration are not retried. Because the timer is independent of the skill, a hung activity keeps heartbeating until the 10 minute StartToClose timeout.

## Health

| Endpoint | Meaning |
| --- | --- |
| `/healthz` | Liveness. Always returns 200 with `{"status":"ok"}` while the process serves HTTP, including when Temporal is down. |
| `/readyz` | Returns 200 while the inner Temporal worker is running and 503 before the first worker starts and between workers. It reflects the inner worker, not connection health: if the connection is lost mid-run, it stays 200 until the inner worker exits. |

Kubernetes uses these paths for the liveness and readiness probes.

## Configuration

These are the environment variables the steward reads. Dev values are in [`workloads/dependency-steward/`](https://github.com/spudossity/gitops/tree/71a2fe79fcc605620728d8788345dd44ef2d11c4/workloads/dependency-steward).

| Variable | Default | Dev | Purpose |
| --- | --- | --- | --- |
| `STEWARD_SCHEDULE_INTERVAL_MINUTES` | `180` | `180` | Whole minutes from 1 to 1440. Any other value, including an empty one, fails startup. Read only at startup; changing it in gitops restarts the pods, and the new value is applied by reconciliation. |
| `TEMPORAL_ADDRESS` | `temporal.temporal.svc.cluster.local:7233` | same as default | Temporal server address. |
| `MCP_GATEWAY_URL` | none, required | `http://mcp-gateway.mcp-gateway-dev.svc.cluster.local/mcp` | McpGateway URL. `/mcp` is appended if missing. |
| `MCP_TOKEN_PATH` | none | `/var/run/secrets/spudossity/mcp-token/token` | File containing the projected token sent to McpGateway. If unset, requests carry no token. |
| `AGENT_PUBLIC_URL` | `http://dependency-steward.dependency-steward-dev.svc.cluster.local` | same as default | URL advertised in the agent card. |
| `AGENT_VERSION` | `0.0.0` | `0.3.1` | Version advertised in the agent card. The dev overlay runs image `0.4.0` but does not override this base value. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | none | `http://otel-collector-cluster-collector.observability.svc.cluster.local:4317` | Enables OTLP export of traces and metrics when non-empty. |

The container image also sets `ASPNETCORE_HTTP_PORTS=8080`, `DOTNET_EnableDiagnostics=0`, and `TMPDIR=/tmp`.

## Observability

The steward exports metrics from meter `spudossity.agent_sdk`. Temporal tracing and the steward's HTTP traces are exported with `service.name = dependency-steward`.

| Metric | Type | Meaning |
| --- | --- | --- |
| `steward.schedule.reconciliations` | Counter | Reconciliation attempts. Attribute `steward.schedule.result` is `created`, `updated`, `unchanged`, or `failed`. Failures also carry `error.type`, the exception type name. |
| `steward.schedule.overdue` | Observable gauge | `1` when an unpaused schedule's latest action is older than the interval plus 30 minutes (3 hours 30 minutes by default); otherwise `0`. Falls back to the schedule's creation time, or to the steward's start time if no reconciliation has succeeded. It keeps using the last known snapshot while Temporal is unreachable, and a paused schedule reports `0`. |

The steward logs an information message when it creates or updates the schedule, a debug message when it is unchanged, and a warning when reconciliation fails.

The Grafana rule `StewardScheduleOverdue` ([rule file](https://github.com/spudossity/gitops/blob/71a2fe79fcc605620728d8788345dd44ef2d11c4/apps/otel-backend/base/grafana/alerting/rules-dependency-steward.yaml)) fires when `max(steward_schedule_overdue) > 0` for 10 minutes. `steward_schedule_overdue` is the Prometheus name of `steward.schedule.overdue`. `noDataState` is `Alerting`, so a missing series also fires, whether or not Temporal is up. A query execution error does not fire the alert (`execErrState: OK`). The rule carries the label `notify: lead-engineer`. Grafana is in-cluster and AKS is stopped at nights and on weekends, so the alert does not page then.

The Grafana Cloud copy of `StewardScheduleOverdue` differs on purpose. Do not change one to match the other.

- **Grafana Cloud** ([spudossity/infra#85](https://github.com/spudossity/infra/pull/85), `modules/grafana-alerting`): expr `max(steward_schedule_overdue) or on() (count(argocd_app_info) * 0 + 1 unless on() count(steward_schedule_overdue))`, `noDataState = OK`, `execErrState = Error`. Cloud keeps evaluating while AKS is stopped, so it needs the Argo CD guard to stay quiet when the whole cluster is off and still fire when the cluster is up and the steward is silent.
- **In-cluster otel-lgtm** (gitops `rules-dependency-steward.yaml`): `max(steward_schedule_overdue)`, `noDataState = Alerting`, `execErrState = OK`. That is safe there because in-cluster Grafana stops with the cluster. It goes away when otel-lgtm is removed.

## Idempotency

Triage adds the marker `<!-- dependency-steward:v1 head=<headSha> -->` to each comment. It skips a PR when a comment by `spudossity-dependency-steward[bot]` already contains the marker for the current head. A new head commit gets a new note. Triage checks the marker on the first read and again after re-reading the PR just before posting. It does not post if the PR is closed, if the head changed, or if the comment list is truncated.

The check and the comment are not atomic. If two attempts or runs overlap, such as a retry alongside an earlier attempt or an A2A run alongside a scheduled run, both can pass the check and post a duplicate comment. This is an accepted risk.

Errors for an individual PR are recorded in that run's `failed` result list, and triage continues with the other PRs.

## Constraints

- AKS is stateless. Do not add PVCs or managed disks. The steward uses only an `emptyDir` for `/tmp` and a projected token volume.
- Do not add long-lived or looping workflows. Each run is a short workflow, and periodic reconciliation stays in the .NET hosted loop. If a workflow ever needs a loop, it must use Continue-As-New.
- A change to workflow code that could affect in-flight runs must use `Workflow.Patched`. Otherwise the change can cause a non-determinism error and stall those runs.

## Operations

Run `scripts/dev-access.sh` from `spudossity/gitops` to reach the Temporal UI at `http://localhost:8233` and Grafana at `http://localhost:3000`. In Temporal, open the schedule `dependency-steward-schedule`. Its workflows can be found with `TemporalScheduledById = 'dependency-steward-schedule'`.

- **Pause or resume:** pause or unpause the schedule in the Temporal UI. Pause it rather than deleting it: the next reconciliation recreates a deleted schedule and starts a run. Pausing suppresses the overdue gauge and leaves on-demand A2A calls available. If Temporal restarts, the recreated schedule is unpaused; pause it again if needed.
- **Trigger a run:** trigger `dependency-steward-schedule` in Temporal. Skip applies, so no new run starts while a run from the same schedule is active. For a single skill, a subset of repositories, or a dry run, send an on-demand A2A request, for example through the orchestrator.
- **Change the interval:** edit `STEWARD_SCHEDULE_INTERVAL_MINUTES` in `workloads/dependency-steward/overlays/aks-eastus2-01/dev/kustomization.yaml`. Reconciliation overwrites interval changes made directly in Temporal.
- **`StewardScheduleOverdue` fired:** either an unpaused schedule has started no run within its interval plus 30 minutes, or Grafana has no `steward_schedule_overdue` data. Check:
  1. `kubectl -n dependency-steward-dev get pods` and `kubectl -n dependency-steward-dev logs deploy/dependency-steward` for restarts and for the warnings `Temporal worker is not running` and `Steward schedule reconciliation failed`.
  2. Whether the Temporal pod is running: `kubectl -n temporal get pods`.
  3. The schedule in Temporal UI, including its recent actions and skipped runs. A long-running scheduled workflow causes later ticks to be skipped until it ends or reaches 90 minutes.
  4. If the metric is missing but the steward is healthy, check `OTEL_EXPORTER_OTLP_ENDPOINT` and the OpenTelemetry collector.

## References

- [Design: Dependency steward Temporal Schedule](../architecture/designs/dependency-steward-temporal-schedule.md)
- [agent-framework#106](https://github.com/spudossity/agent-framework/pull/106): connection retries and heartbeats
- [agent-framework#111](https://github.com/spudossity/agent-framework/pull/111): single inner worker on replacement and shutdown
- [agent-framework#110](https://github.com/spudossity/agent-framework/pull/110): Temporal Schedule and reconciliation
- [agent-framework#109](https://github.com/spudossity/agent-framework/pull/109) and [release v0.4.0](https://github.com/spudossity/agent-framework/releases/tag/v0.4.0)
- [gitops#190](https://github.com/spudossity/gitops/pull/190): dev interval and overdue alert
- [gitops#192](https://github.com/spudossity/gitops/pull/192): dev deployment of 0.4.0
