# Design Template

- **Status:** Draft | Approved | Superseded
- **Parent Feature issue:** (link)
- **Conformance sign-off:** (link to Architect's comment on the parent)

## Context

Describe the problem, the current system, and why the change is needed.

## Goals and non-goals

List what the feature must do and what is out of scope.

## Components and data flow

Describe the components and how data moves between them.

```mermaid
flowchart LR
    A[Component A] --> B[Component B]
```

## Module boundaries

List the modules, what each one owns, and the files that contain it.

## Contracts (types and APIs)

Define the new or changed types, APIs, and data formats.

## Failure model

List the failure cases and how the system detects, handles, and recovers from each.

## Security and identity

Describe which identities access which resources, their permissions, and the trust boundaries.

## Observability

List the logs, metrics, traces, and alerts for the feature.

## Rollout and rollback

Describe how to deploy the feature and how to roll it back.

## Verification plan

List the tests and checks that show the implementation matches the design.

## Open questions

List unresolved decisions and who will resolve each one.
