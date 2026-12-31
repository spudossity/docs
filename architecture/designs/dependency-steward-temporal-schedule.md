# Design: Dependency steward Temporal Schedule

- **Status:** Draft
- **Parent Feature issue:** [spudossity/.github#59](https://github.com/spudossity/.github/issues/59)
- **Conformance sign-off:** pending

This design supersedes [gitops#184](https://github.com/spudossity/gitops/issues/184). Snapshots: agent-framework `3d922a0` (identical to `v0.3.1`), gitops `7ea7c82`, and open gitops PR #163 at `e3c8629`.

## Context

**Measured:** neither gitops main nor the current head of [gitops#163](https://github.com/spudossity/gitops/pull/163) contains the trigger CronJob. The trigger existed only in that PR until `spudossity-devops[bot]` removed it in [e3c8629](https://github.com/spudossity/gitops/commit/e3c8629c3c18f70f4c473da211af609d7831c674) on December 30, 2026. The steward deployment itself is still in #163. The historical trigger ran at `15 */3 * * *` (UTC) and sent the orchestrator this prompt: `Delegate to peer dependency-steward: run triage_renovate_prs, then check_acr_mirrors.` ([`gitops@a40d3e3:apps/dependency-steward-trigger/base/cronjob.yaml:8`](https://github.com/spudossity/gitops/blob/a40d3e3b4e9c781277b629660a6df043d84446b1/apps/dependency-steward-trigger/base/cronjob.yaml#L8), [`gitops@a40d3e3:apps/dependency-steward-trigger/base/trigger.mjs:3-16`](https://github.com/spudossity/gitops/blob/a40d3e3b4e9c781277b629660a6df043d84446b1/apps/dependency-steward-trigger/base/trigger.mjs#L3-L16)). It then polled the orchestrator task ([`gitops@a40d3e3:apps/dependency-steward-trigger/base/trigger.mjs:33-42`](https://github.com/spudossity/gitops/blob/a40d3e3b4e9c781277b629660a6df043d84446b1/apps/dependency-steward-trigger/base/trigger.mjs#L33-L42)).

**Measured:** `StewardRunWorkflow`, registered as `AgentRunWorkflow`, takes one `AgentTaskRequest` and runs exactly one `RunStewardSkillActivity` (10 minute StartToClose, 3 attempts) ([`agent-framework:src/DependencySteward/StewardRun.cs:12-18`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardRun.cs#L12-L18), [`agent-framework:src/DependencySteward/StewardRun.cs:33-49`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardRun.cs#L33-L49)). The orchestrator was responsible for turning the prompt into the two separate skill calls. The steward rejects a natural-language string as triage input because input must be an object ([`agent-framework:src/DependencySteward/StewardSkills.cs:23-41`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardSkills.cs#L23-L41)).

**Measured:** the steward connects to `TEMPORAL_ADDRESS` and runs a worker on `agent.dependency-steward` ([`agent-framework:src/DependencySteward/Program.cs:22-27`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/Program.cs#L22-L27), [`agent-framework:src/DependencySteward/Program.cs:58-61`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/Program.cs#L58-L61), [`agent-framework:src/AgentSdk/A2A/TemporalTaskBackend.cs:12`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/A2A/TemporalTaskBackend.cs#L12)). No namespace is configured, so the SDK default `default` applies. Temporalio 1.23.0 is pinned ([`agent-framework:Directory.Packages.props:6-8`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/Directory.Packages.props#L6-L8)) and includes `CreateScheduleAsync`, `GetScheduleHandle`, and `ScheduleHandle.DescribeAsync`, `UpdateAsync`, `PauseAsync`, `TriggerAsync`, and `DeleteAsync`.

**Measured:** Temporal is a single-replica `server start-dev` Deployment with `Recreate` strategy and no volumes ([`gitops:apps/temporal/base/deployment.yaml:8-11`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/temporal/base/deployment.yaml#L8-L11), [`gitops:apps/temporal/base/deployment.yaml:26-41`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/temporal/base/deployment.yaml#L26-L41)). Its state does not survive a restart ([`docs:architecture/overview.md:114`](https://github.com/spudossity/docs/blob/83484312951ba8b8e1ea03054cc54d6d34c7523a/architecture/overview.md#L114)). Gatekeeper blocks persistent disks ([`gitops:apps/gatekeeper-policies/base/templates/block-persistent-disks.yaml:8-26`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/gatekeeper-policies/base/templates/block-persistent-disks.yaml#L8-L26)).

## Goals and non-goals

- The steward schedules both of its skills every 3 hours through Temporal, with no orchestrator or LLM call to start the run.
- Restore the schedule after every cluster start, cluster rebuild, or Temporal restart.
- Run both skills in order: `triage_renovate_prs`, then `check_acr_mirrors`.
- Keep manual A2A calls to the steward, including delegation from the orchestrator.
- Out of scope: persistent Temporal storage, a generic scheduling framework for other agents, and changes to `AgentSdk.Contracts`.

## Components and data flow

```mermaid
flowchart LR
    G[gitops: steward Deployment and interval] --> W[dependency-steward worker]
    W -->|upsert at startup and every 60s| S[Temporal Schedule dependency-steward-schedule]
    S -->|on creation and every interval| R[StewardScheduledRunWorkflow]
    R -->|1. RunStewardSkillActivity| T[triage_renovate_prs]
    R -->|2. RunStewardSkillActivity| M[check_acr_mirrors]
    T --> MCP[mcp-gateway]
    M --> MCP
    O[orchestrator, manual delegation] -->|A2A, unchanged| E[StewardRunWorkflow]
```

### Schedule ownership and reconciliation

**Inferred design:** add one `BackgroundService`, `StewardScheduleService`, to the steward worker. It uses the existing `ITemporalClient`. The Schedule ID is `dependency-steward-schedule`: it matches the agent name `dependency-steward`, is the same for every replica, and leaves room for other agents to own their own schedules in the same namespace.

1. Describe the schedule with `GetScheduleHandle(id).DescribeAsync()`.
2. If it is `NotFound`, create it with `ScheduleOptions.TriggerImmediately = true`.
3. If it exists, compare the spec, workflow action (type, task queue, base ID, search attributes, timeout), and policy. If nothing differs, write nothing. Otherwise call `UpdateAsync`, which keeps the current schedule state, including a manual pause, without rechecking inside the callback. The callback builds the desired schedule from `input.Description.Schedule.State` and writes it ([`agent-framework@v0.4.0:src/DependencySteward/StewardSchedule.cs:225-234`](https://github.com/spudossity/agent-framework/blob/986ab10ed27fb5de0eb0d2fc03ba83f86796da14/src/DependencySteward/StewardSchedule.cs#L225-L234), [`agent-framework@v0.4.0:src/DependencySteward/StewardSchedule.cs:297`](https://github.com/spudossity/agent-framework/blob/986ab10ed27fb5de0eb0d2fc03ba83f86796da14/src/DependencySteward/StewardSchedule.cs#L297)).
4. If an update finds the schedule deleted, run the reconciliation again.

All replicas use the same ID. If two replicas see no schedule and both create it, Temporal rejects the second create. Temporalio converts gRPC `AlreadyExists` to `ScheduleAlreadyRunningException` (measured, [SDK source](https://github.com/temporalio/sdk-dotnet/blob/cf7091b0bc1514ee1a57961bc25cd5ac4c10603d/src/Temporalio/Client/TemporalClient.Schedules.cs#L93-L104)). The losing replica treats this as success, starts no second run, and describes the schedule once more to correct any drift.

If Temporal is unreachable, the service logs a warning and retries indefinitely with backoff from 1 second to 60 seconds. Resolve the client inside the retry loop so that connection failures are also retried. Each RPC gets a 10 second timeout. This must not block host startup or stop the host. This retries only schedule reconciliation; the worker uses the separate connection wrapper below. In agent-framework `v0.3.1`, `/readyz` reported Temporal unavailability ([`agent-framework:src/AgentSdk/A2A/A2AServer.cs:31-37`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/A2A/A2AServer.cs#L31-L37), [`agent-framework:src/AgentSdk/A2A/TemporalTaskBackend.cs:155-165`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/A2A/TemporalTaskBackend.cs#L155-L165)); the steward's `/readyz` now follows the inner worker, as described under Worker connection below.

**Inferred:** startup-only reconciliation is not enough. Temporal and the steward are separate Deployments, so Temporal can restart and lose all schedules while the steward keeps running. After a successful reconciliation, the same service repeats it every 60 seconds. This restores a lost schedule within about a minute and converges a rolling deployment once all replicas have the same configuration.

### Worker connection

Temporal can start after the steward during the normal morning cluster start. **Measured:** in Temporalio.Extensions.Hosting 1.23.0, `TemporalWorkerService` connects once ([SDK source](https://github.com/temporalio/sdk-dotnet/blob/cf7091b0bc1514ee1a57961bc25cd5ac4c10603d/src/Temporalio.Extensions.Hosting/TemporalWorkerService.cs#L215-L220)). If that fails, the unhandled exception stops the host under .NET's default `BackgroundServiceExceptionBehavior.StopHost`.

Add `StewardTemporalWorkerService`, a `BackgroundService`, only in the steward. In `src/DependencySteward/Program.cs`, replace the `IHostedService` registration added by `AddHostedTemporalWorker` with this wrapper, which owns the original `TemporalWorkerService` and keeps its workflow and activity registrations. **Invariant:** never two workers polling at once.

1. Yield so host startup continues. Resolve the existing `ITemporalClient` and connect with a 10 second timeout per attempt.
2. On a connection failure, log a warning and retry after 1 second, doubling to a maximum of 60 seconds. Keep retrying until connected or the host shuts down; there is no attempt limit.
3. Once connected, start a fresh inner worker and monitor its `ExecuteTask`. If the inner worker throws or exits unexpectedly, log the error, stop and dispose of that inner worker, wait with the same 1–60 second backoff, then reconnect and start a new inner worker with the same registrations. A replacement starts only after the old worker's `ExecuteTask` has completed; if the old worker has not stopped within 10 seconds, the host faults and exits instead of starting a second worker, and Kubernetes restarts the pod, but this hard failure applies only when replacing a failed inner worker. The host stays up through Temporal outages, and a Temporal outage alone still only retries. Reset the backoff after a worker has run for 60 seconds.
4. On host shutdown, cancel any pending retry and stop the inner worker without restarting it. If the inner worker has not stopped within 10 seconds, log a warning and let the host exit normally, without a fault and without starting a second worker.

`/healthz` stays healthy while disconnected; `/readyz` reflects whether the inner Temporal worker is running, not connection health, returning 503 until the first worker starts and while no worker is running between replacements. Liveness uses `/healthz`, so Kubernetes does not restart the pod for a Temporal outage, and the steward is reached only over ClusterIP A2A, where calls cannot complete without Temporal anyway, so flapping readiness on connection loss gains nothing.

### Invariant: no long-lived or looping workflows

- Every scheduled run is a fresh, short `StewardScheduledRunWorkflow` execution, so a long-running worker never builds up history.
- The 60 second reconciliation runs in `StewardScheduleService`, a hosted background service in the worker process, as a .NET loop using the Temporal client. It must not be a Temporal workflow or timer loop, because a long-lived looping workflow grows unbounded history.
- The Schedule's own history is bounded and managed by Temporal.
- If a loop is ever added to a workflow, it must use Continue-As-New.
- Temporal warns at 10,240 events per workflow run and terminates the run at 51,200 events or 50 MB.
- Any change to the workflow code needs Temporal versioning (`Workflow.Patched`) if a run could be in flight during a deploy. A breaking change without `Workflow.Patched` causes a non-determinism error and stalls in-flight runs until the 90-minute workflow execution timeout.

## Module boundaries

| Module | Responsibility | Files |
| --- | --- | --- |
| DependencySteward | New: schedule definition, interval parsing, reconciliation service, worker connection wrapper, and scheduled workflow | New `src/DependencySteward/StewardSchedule.cs` |
| DependencySteward | Register the services, worker connection wrapper, and new workflow | `src/DependencySteward/Program.cs` |
| DependencySteward | Manual workflow and shared activity; add the activity heartbeat timer and share the activity options with the scheduled workflow | `src/DependencySteward/StewardRun.cs` |
| AgentSdk | Export the new metrics | `src/AgentSdk/Observability/Telemetry.cs` |
| AgentSdk.Contracts | No change | `src/AgentSdk/Contracts/*` |
| gitops | Deliver cadence, add alert, remove any remaining trigger | `workloads/dependency-steward/overlays/aks-eastus2-01/dev/kustomization.yaml`, `apps/otel-backend/base/` |

## Contracts (types and APIs)

No change to the 0.3.1 contracts in `src/AgentSdk/Contracts` ([`agent-framework:src/AgentSdk/Contracts/Contracts.cs:121-133`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/Contracts/Contracts.cs#L121-L133)). `StewardRunWorkflow` keeps its existing behavior for manual calls; its only change is the activity `HeartbeatTimeout` below.

**Measured:** a Temporal schedule stores a fixed action, and the existing workflow runs only one of the two skills. **Inferred:** the smallest way to preserve both skills in one ordered run is one internal workflow on the same steward worker:

```csharp
internal sealed record StewardScheduleOptions(TimeSpan Interval);

internal sealed class StewardScheduleService : BackgroundService
{
    internal const string ScheduleId = "dependency-steward-schedule";
    // ReconcileAsync: describe, create or update, using ITemporalClient.
}

[Workflow("StewardScheduledRunWorkflow")]
internal sealed class StewardScheduledRunWorkflow
{
    [WorkflowRun]
    public Task<IReadOnlyList<AgentTaskResult>> RunAsync(); // signature only
}
```

### Schedule

| Field | Value |
| --- | --- |
| Namespace | `default` |
| Schedule ID | `dependency-steward-schedule` |
| Spec | One `ScheduleIntervalSpec` with `Every = Interval`, `Offset = 0`, no jitter |
| Create | `TriggerImmediately = true`, unpaused, no backfills |
| Overlap | `ScheduleOverlapPolicy.Skip` |
| Catch-up window | 5 minutes |
| Pause on failure | `false`, so one failed run does not stop later runs |

**Cadence.** Read `STEWARD_SCHEDULE_INTERVAL_MINUTES` at startup. If unset, use 180. Accept whole minutes from 1 to 1440; reject anything else before the host starts. Intervals align to the Unix epoch, so the default ticks are 00:00, 03:00, ... 21:00 UTC, replacing the old :15 ticks. Gitops sets the variable directly in the `dependency-steward` container through a patch in the dev overlay, so a change rolls the pods. The restarted worker applies the new value through the upsert. No hot reload. The built-in default lets the worker ship before the gitops change.

### Workflow identity and input

- Base Workflow ID: `agent:dependency-steward:scheduled`. Temporal appends `-` and the UTC RFC 3339 action time, for example `agent:dependency-steward:scheduled-2026-12-30T15:00:00Z`. Task queue: `TaskQueues.For("dependency-steward")`.
- Keep the timestamp. It gives every run a unique ID. Manual runs keep `agent:{agentName}:{taskId}` ([`agent-framework:src/AgentSdk/A2A/TemporalTaskBackend.cs:35`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/A2A/TemporalTaskBackend.cs#L35)). The literal `scheduled` cannot collide with a GUID. Scheduled runs are viewed in Temporal and are not addressable through A2A `tasks/get`, which builds its ID from a GUID ([`agent-framework:src/AgentSdk/A2A/TemporalTaskBackend.cs:77`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/A2A/TemporalTaskBackend.cs#L77)).
- Set `WorkflowOptions.TypedSearchAttributes`: `AgentName = dependency-steward`, `SkillId = scheduled_run`. Both attributes are already registered ([`gitops:apps/temporal/base/deployment.yaml:36-40`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/temporal/base/deployment.yaml#L36-L40)). Leave `UserId`, `SessionId`, and `ParentTaskId` unset. Temporal adds `TemporalScheduledById` and `TemporalScheduledStartTime`.
- The scheduled workflow takes no arguments. For each skill, in order, it builds an existing `AgentTaskRequest` with `TaskId = Workflow.NewGuid()` (deterministic on replay), `CallerAgent = "dependency-steward"`, the skill ID, `Input = {}`, and `Budget = new TaskBudget(1000, 4)`. The steward activity does not read the budget ([`agent-framework:src/DependencySteward/StewardRun.cs:12-30`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardRun.cs#L12-L30)); the budget constructor requires positive values ([`agent-framework:src/AgentSdk/Contracts/Contracts.cs:54-78`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/Contracts/Contracts.cs#L54-L78)). Leave `Traceparent` unset.
- The old prompt therefore maps to two fixed calls with empty object input: triage all installed repositories and post comments, then check mirrors. The old 100,000-token budget is dropped.
- Both calls use `RunStewardSkillActivity` with the existing 10 minute StartToClose timeout and 3 attempts, plus a new `HeartbeatTimeout` of 60 seconds. Set the same heartbeat timeout in the manual `StewardRunWorkflow`. In `StewardActivities.RunSkillAsync`, send a heartbeat immediately and then every 15 seconds from a background loop for the whole activity, because one PR or mirror check can spend more than 60 seconds in tool calls. Stop the loop when the activity's cancellation token fires, and stop and await it in `finally` when the activity completes or fails. `StewardSkills` needs no change. Set the workflow execution timeout to 90 minutes so a stuck run eventually ends and stops blocking later runs.

The comment marker prevents duplicate comments for sequential attempts. Triage checks the marker when it first reads a PR ([`agent-framework:src/DependencySteward/StewardSkills.cs:118-122`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardSkills.cs#L118-L122)), then reads the PR again and rechecks the marker immediately before calling `github_comment_pr` ([`agent-framework:src/DependencySteward/StewardSkills.cs:149-171`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardSkills.cs#L149-L171); the check itself is [`agent-framework:src/DependencySteward/StewardSkills.cs:162-165`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardSkills.cs#L162-L165)). Keep this existing recheck; no additional check is needed. It is not atomic: the gateway posts the comment without checking the marker ([`agent-framework:src/McpGateway/GitHubTools.cs:325`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/McpGateway/GitHubTools.cs#L325)). After a heartbeat timeout, the old attempt may still be running, especially if the pod is partitioned and has not received cancellation. If two overlapping attempts both pass the recheck before either comment is posted, both can post a duplicate comment. The 15 second heartbeats reduce false timeouts but do not eliminate this window. Accept this residual risk rather than adding a distributed lock; the steward remains read-and-comment only.
- Return both results, which keeps the mirror check output visible in Temporal UI.

## Failure model

| Failure | Behavior |
| --- | --- |
| Temporal unreachable at startup or later, or worker exits unexpectedly | `StewardTemporalWorkerService` stops the failed inner worker if needed, reconnects, and starts a new one only after the old worker's `ExecuteTask` has completed (see the next row if the old worker does not stop). It and `StewardScheduleService` log and retry with exponential backoff capped at 60 seconds. The host stays up and recovers without a pod restart. |
| Replacing a failed inner worker that is still running 10 seconds after stop was requested | `StewardTemporalWorkerService` logs an error and does not dispose the old worker or start a second one. The host faults and exits, and Kubernetes restarts the pod. |
| Two replicas create the schedule together | One create succeeds and triggers one run. The other gets `ScheduleAlreadyRunningException`. |
| Steward pod dies or activity stops heartbeating | Temporal detects the missing heartbeat after 60 seconds and retries the activity, up to 3 attempts. A previous attempt may still be running; see the comment marker race above. |
| Temporal pod, cluster, or AKS restart | Temporal state is lost. The steward recreates the schedule and starts one run. Lost in-flight runs are not recovered. |
| Invalid interval | Fail startup with an error naming `STEWARD_SCHEDULE_INTERVAL_MINUTES`. |
| A skill fails after its retries | Record the failure. If triage fails, still run the independent mirror check. Then fail the scheduled workflow with an `ApplicationFailureException` naming the failed skills, so Temporal marks it Failed. On cancellation, stop and propagate it. |
| Previous scheduled run still active at the next tick | Skip the tick and do not queue it. |

### Cluster downtime and catch-up

The cluster runs on weekdays from about 08:17 to 18:23 ET in winter; the power schedule is fixed in UTC ([`docs:architecture/overview.md:58`](https://github.com/spudossity/docs/blob/83484312951ba8b8e1ea03054cc54d6d34c7523a/architecture/overview.md#L58)). Nothing needs to pause or unpause the schedule around those times, because Temporal itself is down.

**Inferred from the stateless deployment:** Temporal loses the schedule, its history, and any running workflow whenever the cluster stops or is rebuilt. A catch-up window cannot recover anything from a server that starts empty. Recreating the schedule is therefore required, and `TriggerImmediately` provides exactly one run when that schedule is created. Restarting only the steward finds the existing schedule and starts nothing.

Set `CatchupWindow` to 5 minutes; the default is one year. This lets an existing schedule start an action after a brief Temporal delay without replaying older missed intervals. A newly created schedule has no missed actions: when Temporal starts empty, `TriggerImmediately` starts exactly one run on creation. The window only limits how late an existing schedule may start an action. It does not limit workflow execution: the steward can pick up an already started workflow when its worker becomes ready.

With `Skip`, Temporal never queues actions behind a running workflow from the same schedule. If a tick arrives while the startup run is still active, that tick is dropped. No old intervals are backfilled. A later tick that arrives after the startup run has finished starts a normal run as part of the regular cadence.

Manual A2A runs are outside this schedule's overlap policy and can still run at the same time.

## Security and identity

- No new identity, secret, permission, or network path. The steward already reaches Temporal on 7233 and mcp-gateway with its projected token ([`gitops#163:workloads/dependency-steward/base/networkpolicy.yaml:45-60`](https://github.com/spudossity/gitops/blob/e3c8629c3c18f70f4c473da211af609d7831c674/workloads/dependency-steward/base/networkpolicy.yaml#L45-L60), [`gitops#163:workloads/dependency-steward/base/deployment.yaml:69-79`](https://github.com/spudossity/gitops/blob/e3c8629c3c18f70f4c473da211af609d7831c674/workloads/dependency-steward/base/deployment.yaml#L69-L79)).
- **Measured:** Temporal's NetworkPolicy admits all workload namespaces ([`gitops:apps/temporal/base/networkpolicy.yaml:13-25`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/temporal/base/networkpolicy.yaml#L13-L25)). The steward's gateway ToolPolicy remains the limit on what a run can do: five tools, read and comment only ([`gitops#163:workloads/mcp-gateway/base/tool-policy.json:6-10`](https://github.com/spudossity/gitops/blob/e3c8629c3c18f70f4c473da211af609d7831c674/workloads/mcp-gateway/base/tool-policy.json#L6-L10)).
- Operators can pause, resume, or delete the schedule through the port-forwarded Temporal UI ([`gitops:scripts/dev-access.sh:19`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/scripts/dev-access.sh#L19)). A deleted schedule is recreated by the next reconciliation; pause it to stop scheduling temporarily.

## Observability

- **Traces:** existing Temporal `TracingInterceptor` spans cover schedule RPCs, workflows, and activities ([`agent-framework:src/DependencySteward/Program.cs:23-27`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/Program.cs#L23-L27), [`agent-framework:src/AgentSdk/Observability/Telemetry.cs:61-65`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/Observability/Telemetry.cs#L61-L65)). Resource `service.name = dependency-steward` is already set ([`agent-framework:src/AgentSdk/Observability/Telemetry.cs:60`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/Observability/Telemetry.cs#L60)). Do not store the startup trace context in the schedule action.
- **Logs:** information with `ScheduleId` and `Result` (`created` or `updated`) when the schedule changes; warnings with the exception and the retry delay when reconciliation fails. The logs do not include the schedule interval. Unchanged reconciliations are logged at debug level with `ScheduleId` ([`agent-framework@v0.4.0:src/DependencySteward/StewardSchedule.cs:113-120`](https://github.com/spudossity/agent-framework/blob/986ab10ed27fb5de0eb0d2fc03ba83f86796da14/src/DependencySteward/StewardSchedule.cs#L113-L120), [`agent-framework@v0.4.0:src/DependencySteward/StewardSchedule.cs:146-148`](https://github.com/spudossity/agent-framework/blob/986ab10ed27fb5de0eb0d2fc03ba83f86796da14/src/DependencySteward/StewardSchedule.cs#L146-L148), [`agent-framework@v0.4.0:src/DependencySteward/StewardSchedule.cs:171-178`](https://github.com/spudossity/agent-framework/blob/986ab10ed27fb5de0eb0d2fc03ba83f86796da14/src/DependencySteward/StewardSchedule.cs#L171-L178)). Neither `StewardRunWorkflow` nor `StewardScheduledRunWorkflow` writes logs.
- **Metrics:** register meter `spudossity.agent_sdk` with `AddMeter`; current metrics export only ASP.NET and HTTP instrumentation ([`agent-framework:src/AgentSdk/Observability/Telemetry.cs:69-71`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/AgentSdk/Observability/Telemetry.cs#L69-L71)). Add:
  - counter `steward.schedule.reconciliations`, with `steward.schedule.result` = `created`, `updated`, `unchanged`, or `failed`; set the semantic convention `error.type` on failures.
  - observable gauge `steward.schedule.overdue`: 1 when an unpaused schedule has had no action for longer than `Interval + 30 minutes`, otherwise 0. Compute it from the latest `ScheduleInfo.RecentActions`, falling back to `CreatedAt`. If Temporal remains unreachable, keep calculating from the last known time. If the initial reconciliation has not succeeded, use the time the steward started.
- **Temporal UI:** schedule `dependency-steward-schedule` shows next actions, recent actions, and skipped counts. Workflow query: `TemporalScheduledById = 'dependency-steward-schedule'`.
- **Alert:** add one Grafana rule, `apps/otel-backend/base/grafana/alerting/rules-dependency-steward.yaml`, register it in `apps/otel-backend/base/kustomization.yaml` ([`gitops:apps/otel-backend/base/kustomization.yaml:16-24`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/otel-backend/base/kustomization.yaml#L16-L24)), and enable it. For the default cadence, alert when no scheduled run has started for 3 hours 30 minutes. The gauge adjusts to a changed interval. The `StewardScheduleOverdue` alert fires when `max(steward_schedule_overdue) > 0` for 10m, and a missing series alerts through `noDataState: Alerting` ([gitops#190](https://github.com/spudossity/gitops/pull/190)). Use the existing `notify: lead-engineer` label. An intentionally paused schedule suppresses the overdue gauge.

  Grafana is in-cluster and stops with the cluster, so it does not page at nights or on weekends; a missing gauge means the steward stopped reporting; a long Temporal outage can page, which is acceptable for stateless `start-dev` Temporal.

  **Cloud and in-cluster copies differ on purpose.** Do not change one to match the other.
  - **Grafana Cloud** ([spudossity/infra#85](https://github.com/spudossity/infra/pull/85), `modules/grafana-alerting`): expr `max(steward_schedule_overdue) or on() (count(argocd_app_info) * 0 + 1 unless on() count(steward_schedule_overdue))`, `noDataState = OK`, `execErrState = Error`. Cloud keeps evaluating while AKS is stopped, so it needs the Argo CD guard to stay quiet when the whole cluster is off and still fire when the cluster is up and the steward is silent.
  - **In-cluster otel-lgtm** (gitops `rules-dependency-steward.yaml`): `max(steward_schedule_overdue)`, `noDataState = Alerting`, `execErrState = OK`. That is safe there because in-cluster Grafana stops with the cluster. It goes away when otel-lgtm is removed.

OpenTelemetry semantic conventions define `service.name` and `error.type`, but no schedule-specific metric that fits here, so the new metric names are custom. Existing Temporal server metrics are dropped unless allowlisted ([`gitops:apps/otel-collector/base/otel-collector-cluster.yaml:82-85`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/apps/otel-collector/base/otel-collector-cluster.yaml#L82-L85)); leave that filter unchanged.

## Rollout and rollback

### Rollout

1. Merge this design after Code Reviewer approval.
2. Release agent-framework as a new SemVer minor version and deploy that `dependency-steward` image. The steward deployment in gitops PR #163 must exist first. Its current head has no trigger; do not restore the trigger there.
3. Verify the initial run in Temporal UI: one schedule, and one workflow that ran triage and then the mirror check.
4. In the single gitops PR, set `STEWARD_SCHEDULE_INTERVAL_MINUTES` to `180` in the dev overlay, add the alert, and remove any remaining trigger.

### Removal

If gitops still contains the trigger when the gitops work starts, delete:

- the whole `apps/dependency-steward-trigger/` directory: `base/trigger.mjs`, `cronjob.yaml`, `serviceaccount.yaml`, `networkpolicy.yaml`, `kustomization.yaml`, and `overlays/aks-eastus2-01/dev/kustomization.yaml`;
- `clusters/aks-eastus2-01/dev/apps/dependency-steward-trigger.yaml`, the Argo CD Application `dev-dependency-steward-trigger`.

The root app-of-apps collects `clusters/aks-eastus2-01/*/apps/*.yaml` and has pruning enabled ([`gitops:clusters/aks-eastus2-01/root-app.yaml:12-25`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/clusters/aks-eastus2-01/root-app.yaml#L12-L25)). The workload ApplicationSet only reads `workloads/` ([`gitops:clusters/aks-eastus2-01/dev/apps/workloads.yaml:16-21`](https://github.com/spudossity/gitops/blob/7ea7c82304af249f376ccd50ac5d870996745e66/clusters/aks-eastus2-01/dev/apps/workloads.yaml#L16-L21)). Search gitops for `dependency-steward-trigger` and `trigger.mjs` to confirm no references remain.

Keep the orchestrator's access to the steward, agent-registry discovery, and the steward's A2A endpoint, because they still serve manual delegation. The Renovate image in `mirror/images.yaml` is still used by `apps/renovate/base/cronjob.yaml` and stays.

### Avoiding double runs

**Measured:** under the current branches there is no overlap, because the trigger was already removed before the steward was deployed. Until the new worker ships, a steward deployed from #163 runs only on manual calls.

**Inferred:** if a legacy CronJob is nevertheless present, do not run both. Temporal's Skip policy only covers workflows started by the same schedule. Sequential duplicate runs skip comments already posted for the same PR head ([`agent-framework:src/DependencySteward/StewardSkills.cs:118-122`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardSkills.cs#L118-L122), [`agent-framework:src/DependencySteward/StewardSkills.cs:161-166`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/src/DependencySteward/StewardSkills.cs#L161-L166)), but two concurrent runs can both check before either posts and write duplicate comments. In that case, suspend the legacy CronJob in gitops and wait for its active Jobs, including orchestrator workflows it started, to finish before deploying the new worker. Then do steps 2–4. Keep the suspended manifests until the first scheduled run is verified, as a rollback path.

### Rollback

1. Scale the new steward to zero, then delete `dependency-steward-schedule` through Temporal. An older worker does not register `StewardScheduledRunWorkflow` and does not remove the schedule.
2. Finish or terminate any active scheduled workflow, then deploy the previous image and restore the replica count.
3. Restore the legacy trigger only if rollback requires automatic scheduled runs. Revert the gitops cadence and alert changes.
4. No contract or data migration is needed.

## Verification plan

- **Integration tests** in `tests/DependencySteward.Tests/`, using the local Temporal server already used by `HostTests`:
  - Starting the steward creates exactly one schedule with the expected action, interval, search attributes, Skip, and 5 minute catch-up window.
  - Restarting the steward twice leaves the same schedule, with no update and no additional run.
  - Two concurrent reconciliations against an empty server create one schedule and one initial run.
  - Changing the interval and restarting updates it. An operator pause survives a restart. Invalid interval values fail startup.
  - Restart only the Temporal test server, on the same address, while leaving the steward running. Without restarting the steward, assert that the steward stays up, reconciles and recreates the schedule, and executes the initial recreated run and a subsequent triggered run to completion. The initial recreated run is the only run created by the restart.
  - Starting the steward before Temporal, then starting Temporal, creates the schedule without restarting the steward. The steward process stays up while Temporal is down (`/healthz` healthy, `/readyz` not ready), and its worker then executes the initial run to completion.
  - Replacement path: `StopTimeoutFailsHardWithoutStartingASecondWorker` asserts that if a failed inner worker does not stop, the wrapper faults and no second worker starts.
  - Host-shutdown stop-timeout test `StopTimeoutDuringHostShutdownLogsWarningWithoutFaulting`: logs warning, exits normally, no fault, no second worker.
  - Triggering the schedule with Skip while a run is blocked starts no second run.
  - The scheduled workflow runs both skills in order, and a failure in either one marks the workflow Failed after both have run.
  - The scheduled and manual workflows both set a 60 second heartbeat timeout. Using `ActivityEnvironment`, block one tool call across several heartbeat intervals and assert that repeated heartbeats are sent during that call. Assert that the heartbeat loop stops on activity cancellation, completion, and failure.
  - A retry that finds an existing comment marker during the final recheck posts no duplicate comment.
  - Existing manual A2A tests still pass. Those tests must wait for the initial scheduled run or remove `StewardScheduleService` from their test host, because `HostTests` and `StewardRunFailureTests` assert exact comment and file-read counts ([`agent-framework:tests/DependencySteward.Tests/HostTests.cs:80-93`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/tests/DependencySteward.Tests/HostTests.cs#L80-L93), [`agent-framework:tests/DependencySteward.Tests/StewardRunFailureTests.cs:84-90`](https://github.com/spudossity/agent-framework/blob/3d922a0fc5785c6be488b711093823f6d8bb0635/tests/DependencySteward.Tests/StewardRunFailureTests.cs#L84-L90)).
- **Reconciliation test** against the Temporal test server, using the steward host. Shorten the reconciliation interval in this test host only; production remains 60 seconds.
  - Inspect the test host's configured `TemporalWorkerServiceOptions.Workflows` and assert that exactly `AgentRunWorkflow` and `StewardScheduledRunWorkflow` are registered.
  - List all workflow executions on the server after startup, after at least three reconciliation ticks, and after restarting Temporal and then the steward. Assert each time that zero reconcile workflows exist, and that every returned workflow has type `AgentRunWorkflow` or `StewardScheduledRunWorkflow`.
- **Cluster check:** after a cluster start, confirm one initial scheduled run and one regular tick, confirming that the 5 minute catch-up window does not drop normal ticks. Confirm the alert fires in a test when the metric is overdue or absent, and returns to normal afterward.
- **Gitops:** build the affected kustomizations, and confirm no `dependency-steward-trigger` reference remains in gitops and no `dependency-steward-trigger` CronJob, Application, ServiceAccount, or ConfigMap remains in the cluster.

## Alternatives considered

- **Keep the CronJob and call Temporal directly** (a variant of gitops#184): removes the LLM call but keeps a separate deployment, image, and schedule owner. Rejected because the steward should own its schedule.
- **Orchestrator owns the schedule:** makes a deterministic maintenance job depend on the orchestrator and puts ownership in a service that does not run the work.
- **Two schedules, each starting the existing `StewardRunWorkflow` with one skill:** avoids adding a workflow, but loses ordering, needs two schedules, and controls overlap per skill rather than per cycle.
- **Extend `StewardRunWorkflow` with a combined skill:** changes the existing manual workflow and its replay path. A separate internal workflow leaves that path unchanged.

## Open questions

None.
