# ADR 0001: Shared Cross-Environment Stack (`live/shared/`)

- **Status:** Accepted & Merged ([`spudossity/infra#10`](https://github.com/spudossity/infra/issues/10), PR [`#11`](https://github.com/spudossity/infra/pull/11))
- **Date:** 2026-12-21

## Context

`spudossity/infra` `v0.3.0` initially placed an Azure Container Registry inside `live/dev/` (`crspudossitydev`) with the expectation of one registry per environment. In practice, container images are built once and promoted across `dev`, `staging`, and `prod`, and upcoming infrastructure (DNS zones, shared Key Vault, identity/OIDC plumbing) is also shared across environments. Provisioning duplicate registries per environment wastes monthly Azure credits and fragments image promotion.

## Decision

1. Introduce a dedicated `live/shared/` Terragrunt stack for cross-environment singleton resources, starting with `rg-infra-shared` and a single shared ACR (`crspudossity`, `Basic` SKU default, `admin_enabled = false`).
2. Broaden `var.environment` validation in `modules/resource-group` and `modules/container-registry` to `["shared", "dev", "staging", "prod"]` so shared resources reuse the same modules and tag schema without special-casing.
3. Keep `live/_envcommon/` strictly for multi-environment units (`resource-group.hcl`). Inline singleton units directly under `live/shared/<unit>/terragrunt.hcl` rather than maintaining single-caller `_envcommon` files.
4. Isolate state keys by path (`live/shared/<unit>/tofu.tfstate`). Initially reused `stspudossitytfstatedev`, then moved in [`spudossity/infra#22`](https://github.com/spudossity/infra/issues/22) (PR [`#23`](https://github.com/spudossity/infra/pull/23)) to dedicated per-environment state storage (`rg-tfstate-shared` / `stspudossitytfshared` / `tfstate`) resolved authoritatively from each unit's `live/<env>/env.hcl` in `root.hcl` so cross-env Terragrunt dependencies read the dependency's own storage account.
5. Deploy `live/shared/` via `.github/workflows/deploy-shared.yml` backed by a dedicated GitHub `shared` environment and Entra federated credential (`repo:spudossity/infra:environment:shared`).

## Consequences

- **Positive:** Single image registry for all environments; clean home for future cross-env resources; zero drift on `live/dev/resource-group/tofu.tfstate`.
- **Tradeoff:** Requires one additional GitHub Environment (`shared`) and Entra federated credential before `Deploy shared` runs live.
- **Migration:** The legacy `crspudossitydev` registry was cleanly destroyed via OpenTofu (`Deploy dev` run `50852869016`, enabled by PR `#13`) prior to merging PR `#11`, leaving zero orphaned Azure resources.
