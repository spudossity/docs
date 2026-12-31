# Dev Team Workflow

## Issue & PR Model

- **Work-item first:** Every change starts with a GitHub issue created by Lead Engineer (`spudossity-lead-engineer[bot]`) on the **Spudossity Dev Board**.
- **1 issue = 1 repo = 1 PR:** Each implementation issue maps to one repository and one PR. For a new feature, every sub-issue maps to one repository and one PR, and the parent Feature issue in `spudossity/.github` only tracks the work; no PR closes the parent, and Lead Engineer closes it after Architect signs off. Other cross-repository efforts use a parent tracking issue in `spudossity/.github` with child issues in each target repo.
- **Single-token ownership:** Lead Engineer moves the single active `role:*` label (`role:architect`, `role:builder`, `role:qa`, `role:reviewer`, `role:devops`) at each handoff.
- **Issue comments as source of truth:** Meaningful design decisions, verification evidence, review verdicts, and blockers are posted directly on the GitHub issue so progress is auditable in one place.

## Dev Board

The **Spudossity Dev Board** columns are, in order: **Backlog → Blocked → In Design → In Progress → In Review → Done**.

- **Backlog:** Not started.
- **Blocked:** Started but stuck. Record the blocker as a native `blocked_by` link, or as a comment naming it when the blocker isn't an issue (for example, waiting on Justin). Don't use a label.
- **In Design:** The parent Feature issue's card is here while Architect is designing or the design doc is in review.
- **In Progress:** The parent Feature issue's card is here while the build is underway, including PRs still with QA / Verifier and Code Reviewer.
- **In Review:** Features only. The parent Feature issue's card is here once the feature is built and merged and is waiting on Architect's conformance sign-off.
- **Done:** The parent Feature issue's card moves here after Architect's conformance sign-off. Each sub-issue's card moves here when its PR merges. Non-feature cards move here once the work is verified and merged. A docs PR is non-feature work; the docs PR's card moves here when the PR merges after Code Reviewer approves.

## Design & Completion

- **Features:** Every feature needs an Architect design doc merged into `spudossity/docs` before any code is written. Architect writes it from the [design template](../architecture/designs/TEMPLATE.md), Code Reviewer approves it, and Lead Engineer merges it. The feature's build issues are `blocked_by` the design issue.
- **Feature tracking:** Each new feature gets one parent issue with the GitHub issue type `Feature` in `spudossity/.github`, replacing the old parent tracking issue for features. The parent links the merged design doc and only tracks the work; no PR closes it, and Lead Engineer closes it after Architect signs off. The first sub-issue is the design issue in `spudossity/docs`; the design PR closes it, and it blocks every build sub-issue. Each other sub-issue is one repository's single-PR issue, and that PR closes it. All sub-issues are native GitHub sub-issues, with no `Parent:` text in the body and no per-feature labels. Do not convert existing features to this structure.
- **Feature completion:** After the feature is built, Architect follows the parent issue to its sub-issues and then to the PRs that closed them, reviews those PRs together against the design, and posts the conformance sign-off as a comment on the parent Feature issue. A feature is done only with QA / Verifier evidence, Code Reviewer approval, and Architect's conformance sign-off. Lead Engineer closes the parent issue only after Architect signs off.
- **Conformance loop:** When Architect's final review of a feature doesn't pass:
  1. Architect sends Lead Engineer the exact gaps, each with the file, the line, and what the design expects. Architect doesn't sign off and doesn't hand the gaps to Full-Stack Builder.
  2. Lead Engineer moves the parent Feature issue's card back to **In Progress** and files the fixes as sub-issues under that parent. Each gap sub-issue covers one repository and one PR. Closing the sub-issues never closes the parent Feature issue; Lead Engineer closes the parent after Architect signs off.
  3. Full-Stack Builder fixes each gap sub-issue, QA / Verifier verifies the fix, and Code Reviewer reviews it.
  4. Once the PRs for all gap sub-issues merge, the parent Feature issue's card returns to **In Review** for Architect's next pass. Repeat if that pass fails.
- **Exceptions:** Lead Engineer decides whether the work is a feature when filing the issue. A change, including a bug fix, is exempt only if it touches one module and adds no new public API, type, service, or cross-module contract. Everything else is a feature. Designs for exempt changes remain GitHub issue comments.

## Bot Identities

Every Dev Team bot authenticates through its own dedicated GitHub App (`spudossity-*[bot]`) using short-lived installation tokens — never the owner's personal `@spudoss` account.

| Role | GitHub App Identity | Responsibility |
| --- | --- | --- |
| Lead Engineer | `spudossity-lead-engineer[bot]` | Issue creation, board/label handoffs, PR merges |
| Architect | `spudossity-architect[bot]` | Design contracts, ADRs, continuous `spudossity/docs` maintenance |
| Full-Stack Builder | `spudossity-builder[bot]` | Minimal implementation PRs against locked designs |
| QA / Verifier | `spudossity-qa[bot]` | Behavior verification and real-artifact test evidence |
| Code Reviewer | `spudossity-reviewer[bot]` | Adversarial diff review and blast-radius checks |
| DevOps / Release | `spudossity-devops[bot]` | CI/CD pipelines, GitOps, release readiness, deploy prep |

## Guardrails

- **Merge authority:** Only Lead Engineer merges PRs, after CI is green, QA / Verifier provides evidence, and Code Reviewer approves. Feature design docs skip only the QA / Verifier evidence requirement; Lead Engineer merges them after CI is green and Code Reviewer approves.
- **Destructive actions:** Destroying Azure resources, force-pushing, or deleting data always requires the owner's explicit yes.
- **GitHub Actions policy:** Prefer actively maintained official or popular third-party actions pinned to full commit SHAs over custom shell wrapper scripts.
- **Repo defaults:** New `spudossity` repositories default to `public`.

## CI Failure Handback

When CI fails on an open same-repo `claude/*` PR, `spudossity-release[bot]` posts one `@claude` comment (Persona: builder) with the failing jobs and a redacted log excerpt. It posts after the last watched workflow for that commit finishes, so a PR with two CI workflows gets one comment covering every failed workflow. Claude then fixes the failure on the PR branch. Design: [CI failure handback](../architecture/designs/ci-failure-handback.md).

- **Limits:** The handback posts exactly one comment per head SHA and at most 3 per PR. After the third, the next failure gets one notice to Lead Engineer with no `@claude`, and nothing more is posted on that PR. A re-run on the same SHA doesn't post again; a new push gets a new SHA and can get its own comment, within the cap.
- **Conclusions:** Only a `failure` conclusion hands back. `timed_out` and `cancelled` don't.
- **Callers:** `agent-framework`, `gitops`, `infra` and `docs` each have a `.github/workflows/ci-handback.yml` caller, pinned to a released `spudossity/actions` version. `.github` and `actions` have no caller.
- **Backstop:** Lead Engineer's 30-minute watchdog remains the backstop for anything the handback doesn't cover.

## External Review Issue Intake

An independent team of review bots audits shipped solutions and opens GitHub issues across `spudossity` repositories.

- **Non-`optional` issues:** Automatically picked up by the Dev Team webhook intake, triaged by Lead Engineer, and routed through the standard workflow.
- **`optional` issues:** Issues labeled `optional` stay in the Backlog and are not auto-actioned unless prioritized by the owner.
