# ADR 0003: Stateful Domains Use an External Managed Database

- **Status:** Proposed
- **Date:** 2027-01-01
- **Parent Feature issue:** [spudossity/.github#64](https://github.com/spudossity/.github/issues/64)

## Context

A future domain, likely an ERP such as Odoo (on hold), needs durable state. The cluster is stateless by standing rule: Gatekeeper `block-persistent-disks` denies PersistentVolumeClaims, StatefulSets with `volumeClaimTemplates`, and Pod volumes backed by `persistentVolumeClaim`, `ephemeral`, `azureDisk`, `azureFile` or `csi` (`spudossity/gitops` `apps/gatekeeper-policies/base/constraints/block-persistent-disks.yaml`, measured). Its only exception mechanism is `excludedNamespaces`, currently `kube-system`, `kube-public` and `kube-node-lease`.

The dev cluster runs on a weekday schedule and is stopped outside it (`spudossity/infra` `.github/workflows/aks-schedule.yml`, measured). `spudossity/infra` has no database module and no custom VNet/subnet today (measured: no PostgreSQL, MySQL or database files; `modules/aks/main.tf:73-83` uses AKS-managed networking).

## Options

1. **External managed database.** Azure Database for PostgreSQL Flexible Server, provisioned by a new Terragrunt unit in `spudossity/infra`. Network access by firewall rule for the cluster's static outbound IP `pip-aks-infra-dev-outbound` (`172.206.26.122`), or by private endpoint (which requires adding a VNet/subnet in `spudossity/infra`). Credentials synced into the domain namespace by External Secrets from Key Vault, as workloads already do with `ExternalSecret`.
2. **Scoped exception to `block-persistent-disks`** for one domain namespace, via `excludedNamespaces`.

## Decision

Choose option 1. Keep `block-persistent-disks` unchanged, with no namespace exception.

Price, Azure Retail Prices API, `eastus2`, 2027-01-01 (measured): Flexible Server Burstable B1ms is `$0.017/hour`. Always on, about 730 hours, that is about `$12.41/month`, plus storage. It fits the `$150/month` credit alongside the cluster. A private endpoint adds its own hourly and data cost (not priced here).

## Consequences

- The cluster stays stateless. No PVC, no managed disk, no Gatekeeper exception.
- Data survives cluster stop, node replacement and namespace deletion.
- The database bills while the cluster is stopped unless it is stopped too. Flexible Server can be stopped, with a limit on how long it stays stopped (inferred; confirm when the module is designed). Stopping it can follow the cluster schedule.
- Adds an infra module, a Terragrunt unit, a Key Vault secret, and an `ExternalSecret` in the domain. The domain's NetworkPolicy must allow egress to the database on TCP 5432. The v1 internet rule (TCP 443 minus RFC1918 ranges) covers neither TCP 5432 nor private endpoints: if a private endpoint is used, the workload needs an explicit `ipBlock` egress allow for the private endpoint's RFC1918 subnet CIDR.
- Nothing is built by this ADR. The module is designed when a stateful domain is scheduled.
- Option 2 would put state on a disk tied to the cluster lifecycle, break the standing rule, and make the exception mechanism namespace-wide.
