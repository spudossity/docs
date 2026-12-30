# Dev Team Workflow

## Issue & PR Model

- **Work-item first:** Every change starts with a GitHub issue created by Lead Engineer (`spudossity-lead-engineer[bot]`) on the **Spudossity Dev Board**.
- **1 issue = 1 repo = 1 PR:** Each implementation issue maps to one repository and one PR. Cross-repository efforts other than new features use a parent tracking issue in `spudossity/.github` with child issues in each target repo.
- **Single-token ownership:** Lead Engineer moves the single active `role:*` label (`role:architect`, `role:builder`, `role:qa`, `role:reviewer`, `role:devops`) at each handoff.
- **Issue comments as source of truth:** Meaningful design decisions, verification evidence, review verdicts, and blockers are posted directly on the GitHub issue so progress is auditable in one place.

## Design & Completion

- **Features:** Every feature needs an Architect design doc merged into `spudossity/docs` before any code is written. Architect writes it from the [design template](../architecture/designs/TEMPLATE.md), Code Reviewer reviews it, and Lead Engineer merges it. The feature's build issues are `blocked_by` the design issue.
- **Feature tracking:** Each new feature gets one parent issue with the GitHub issue type `Feature`, and that issue links the merged design doc. Each repository's work is a native GitHub sub-issue of the parent, with no `Parent:` text in the body and no per-feature labels. PRs close the sub-issues. Do not convert existing features to this structure.
- **Feature completion:** After the feature is built, Architect follows the parent issue to its sub-issues and then to the PRs that closed them, reviews those PRs together against the design, and signs off on conformance. A feature is done only with QA / Verifier evidence, Code Reviewer approval, and Architect's conformance sign-off. The parent issue closes only after Architect signs off.
- **Exceptions:** Bug fixes and small changes within one module are not features. Their designs remain GitHub issue comments.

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

- **Merge authority:** Only Lead Engineer merges PRs, after CI is green, QA / Verifier provides evidence, and Code Reviewer approves. Feature design docs are the exception and need only green CI and Code Reviewer's review.
- **Destructive actions:** Destroying Azure resources, force-pushing, or deleting data always requires the owner's explicit yes.
- **GitHub Actions policy:** Prefer actively maintained official or popular third-party actions pinned to full commit SHAs over custom shell wrapper scripts.
- **Repo defaults:** New `spudossity` repositories default to `public`.

## External Review Issue Intake

An independent team of review bots audits shipped solutions and opens GitHub issues across `spudossity` repositories.

- **Non-`optional` issues:** Automatically picked up by the Dev Team webhook intake, triaged by Lead Engineer, and routed through the standard workflow.
- **`optional` issues:** Issues labeled `optional` stay in the Backlog and are not auto-actioned unless prioritized by the owner.
