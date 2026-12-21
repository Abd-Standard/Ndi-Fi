# Stellar Contract Threat Model

This document covers the principal threats to the three Ndi-Fi Soroban contracts
(`NdiToken`, `NdiLending`, `NdiStaking`). Each threat is assessed by likelihood,
impact, and the mitigations already in place or recommended.

Linked from: [SECURITY.md](../../SECURITY.md)

---

## Scope

| Contract | Role |
|---|---|
| `NdiToken` | SEP-41 reward and governance token; hard-capped at 1 billion NDI |
| `NdiLending` | ERC-4626-style vault; depositors earn yield from a single authorised borrower |
| `NdiStaking` | LP-token staking pool; rewards paid in NDI from a pre-funded pool |

Out of scope: front-end, off-chain indexers, Stellar validator security, SAC (Stellar Asset Contract)
internals, and third-party liquidity pools that hold LP tokens.

---

## Threat 1 — Owner key compromise

**Contracts affected:** all three

**Description:**
All three contracts are `Ownable`. The owner can pause or unpause contracts, mint unbounded NDI
(up to `MAX_SUPPLY`), upgrade WASM, replace the borrower, change the interest rate and deposit
cap, and perform an emergency withdrawal of all idle assets in NdiLending. A stolen or leaked
owner key gives an attacker full administrative control.

**Likelihood:** Low — requires a targeted key extraction or phishing attack on the key holder.

**Impact:** Critical — an attacker with owner access can drain the lending vault via
`emergency_withdraw` (requires the contract to be paused first), mint NDI up to the supply cap,
or deploy a malicious WASM upgrade.

**Mitigations in place:**
- Ownership transfer is two-step (`propose_admin` / `accept_admin`) in all three contracts,
  preventing a one-transaction takeover via `transfer_ownership` to an attacker-controlled address.
- The `pause` function gates `emergency_withdraw` in NdiLending (`#[when_paused]`), so draining
  idle assets requires two on-chain transactions, giving monitoring tools a window to detect the
  pause before the drain.
- `MAX_SUPPLY` caps minting at 1 billion NDI; minting cannot exceed this regardless of owner action.

**Recommended additional controls:**
- Use a hardware wallet or multisig (e.g. a Stellar multisig account with a quorum threshold) as
  the owner address.
- Rotate the owner key on a schedule and immediately after any team change using the two-step
  transfer.
- Monitor on-chain for `Paused`, `AdminChanged`, and `Upgraded` events (see
  [RUNBOOK.md](../../docs/RUNBOOK.md)).

---

## Threat 2 — Borrower default

**Contracts affected:** NdiLending

**Description:**
NdiLending allows exactly one authorised borrower to draw idle liquidity from the vault. If the
borrower does not repay, depositors cannot withdraw their full principal. Interest on the outstanding
debt continues to compound at the configured rate, increasing the apparent share price, but the
underlying assets are not present to back redemptions.

**Likelihood:** Medium — depends entirely on the creditworthiness and operational continuity of the
single authorised borrower.

**Impact:** High — a full default without partial recovery means depositors lose up to 100% of
deposited assets.

**Mitigations in place:**
- Only one borrower address is authorised at a time, and the owner can clear it (`set_borrower(None)`)
  once debt is fully repaid.
- `set_borrower` fails if debt is currently outstanding, preventing the owner from silently rotating
  the borrower and hiding a default.
- Idle assets visible via `available_liquidity()` and utilisation via `utilization()` are public,
  so depositors can monitor how much of the pool is at risk.

**Recommended additional controls:**
- Set a `deposit_cap` commensurate with the maximum trusted borrower exposure.
- Establish an off-chain credit agreement or collateralisation for the borrower before authorising
  draws above a threshold.
- Monitor the `Borrowed` and `Repaid` events and alert if debt exceeds a configured utilisation
  threshold.

---

## Threat 3 — Reward pool drain (NdiStaking)

**Contracts affected:** NdiStaking

**Description:**
NdiStaking pays rewards from a pre-funded balance of NdiToken held by the contract. If the pool is
exhausted, calls to `claim` and `unstake` that try to pay rewards revert with
`InsufficientRewardPool`. Stakers cannot exit cleanly without forfeiting rewards via
`emergency_withdraw`. An attacker who can predict pool exhaustion could time a large stake to claim
the last rewards, leaving other stakers empty-handed.

**Likelihood:** Medium — pool exhaustion is likely over time if the pool is not topped up; the
timing-attack variant requires knowing the pool balance and reward accrual rate, both of which are
public.

**Impact:** Medium — user rewards are lost; principal (staked LP tokens) is never at risk because
`emergency_withdraw` always returns principal even when the pool is empty (it just forfeits the
reward).

**Mitigations in place:**
- `reward_pool()` is a public read that returns the current NdiToken balance, so operators can
  monitor pool depletion and top up via `fund_rewards` before it runs out.
- `emergency_withdraw` is not gated by `#[when_not_paused]`, so users retain a principal-recovery
  path regardless of pool state or pause state.
- The `min_stake` and `max_stake` bounds set at construction limit the size of a single stake,
  bounding the maximum reward a single actor can claim in one sweep.

**Recommended additional controls:**
- Automate pool top-up: set an alert when `reward_pool()` falls below `total_staked * reward_rate * 30_days / RATE_SCALE` (30 days of forward rewards).
- Consider rate-limiting claims (e.g. one claim per N ledgers per user) in a future version to
  reduce griefing by repeated small claims that churn gas cost.

---

## Threat 4 — TTL expiry and entry archival

**Contracts affected:** all three

**Description:**
Soroban charges rent for persistent and instance storage. If a contract stops receiving calls,
its instance TTL reaches zero and the contract is **archived**: the WASM and all instance-tier
state become inaccessible until an operator calls `stellar contract restore`. Persistent-tier
entries (e.g. individual `Stake(Address)` or `RewardInfo(Address)` records) have their own TTLs
and can be archived independently.

An archived contract is not destroyed — data is preserved on-chain — but it is non-functional
until restored. Temporary-tier entries (e.g. `PendingUnstake(Address)` in NdiStaking,
`PendingAdmin` in NdiToken) are **permanently deleted** when their TTL reaches zero; they cannot
be restored.

**Likelihood:** Low during active protocol usage (every mutating call extends instance TTL to 30
days). Medium for a protocol that becomes inactive for over 30 days with no keeper.

**Impact:**
- Instance archival: Medium — the contract becomes non-callable until restored; no data loss
  except for temporary entries.
- Persistent entry archival: Low — individual user records (stake info, reward info) may expire
  for accounts that have not interacted in 90 days. The user's principal is still on-chain and
  restorable, but the transaction will fail until the entry is restored.
- Temporary entry expiry: Low — `PendingUnstake` expiry is handled gracefully (fallback to
  `stake.unstake_requested_at`). `PendingAdmin` expiry in NdiToken silently cancels the proposal,
  which is intentional.

**Mitigations in place:**
- `extend_instance` is called at the end of every mutating function, so normal protocol activity
  keeps the instance alive automatically.
- Persistent TTLs are extended to 90 days on every read and write to those entries, providing a
  large window for infrequently-active accounts.
- See [RUNBOOK.md — TTL expiry and restore](../../docs/RUNBOOK.md#ttl-expiry-and-restoring-archived-entries)
  for CLI restore procedures.

**Recommended additional controls:**
- Run a keeper job that calls a cheap read function (e.g. `total_staked()`) on each contract once
  per week to prevent instance archival during low-traffic periods.
- Alert if any contract's instance TTL falls below 7 days (the `INSTANCE_TTL_THRESHOLD`).

---

## Threat 5 — Malicious or buggy WASM upgrade

**Contracts affected:** all three

**Description:**
All three contracts use `Upgradeable`. The owner can call `upgrade(new_wasm_hash, operator)` to
replace the live WASM with any hash that has been uploaded to the network. A malicious or
unreviewed upgrade can rewrite arbitrary contract logic while preserving all existing storage,
including user balances and stake records.

**Likelihood:** Very low for an external attacker (requires owner key compromise — see Threat 1).
Low-to-medium for an insider mistake (deploying an untested WASM).

**Impact:** Critical — a malicious upgrade can do anything: drain balances, disable pausing,
re-route rewards.

**Mitigations in place:**
- Upgrades emit an `Upgraded` event with the new WASM hash, enabling post-upgrade monitoring.
- The recommended upgrade procedure in [RUNBOOK.md](../../docs/RUNBOOK.md#upgrade-procedure)
  calls for pausing the contract before upgrading and verifying a view function immediately after.
- The `storage-layout.yml` CI workflow diffs the storage layout between base and PR head and
  fails on incompatible changes, reducing the risk of a storage-corrupting upgrade reaching
  production.

**Recommended additional controls:**
- Require a 48-hour timelock between uploading a new WASM hash and calling `upgrade` in production.
- Run the full test suite (`cargo test --locked`) and a Slither/static-analysis pass on the new
  WASM source before uploading.
- Maintain a WASM hash registry (in `stellar/deployments/`) so any deployed hash can be audited
  against a known source commit.

---

## Threat 6 — Integer overflow and rounding errors

**Contracts affected:** NdiLending (share/asset conversion), NdiStaking (reward accrual),
NdiToken (batch reward minting)

**Description:**
Soroban uses `i128` for token amounts. Unchecked arithmetic or rounding in the wrong direction
can allow a depositor to extract more assets than they deposited (via repeated small deposits and
redemptions), or allow a staker to claim more rewards than they are entitled to.

**Likelihood:** Low — Soroban's `checked_*` arithmetic panics on overflow; the vault uses
`checked_mul_div_with_rounding` from `stellar-contract-utils`.

**Impact:** High if exploitable — could drain the lending vault or staking reward pool over many
transactions.

**Mitigations in place:**
- All arithmetic uses `checked_add`, `checked_sub`, `checked_mul`, `checked_mul_div_with_rounding`
  with explicit `Rounding::Floor` (for user-favourable operations) or `Rounding::Ceil`
  (for protocol-favourable operations).
- `overflow-checks = true` is set in the release build profile (`stellar/Cargo.toml`), so
  arithmetic panics are present even in release WASM.
- The virtual-share offset in NdiLending adds one virtual share and one virtual asset, making
  inflation attacks unprofitable.
- `accrued_rewards` in NdiStaking splits the multiplication to avoid intermediate overflow on
  large stakes.

**Recommended additional controls:**
- Add invariant fuzz tests that verify `convert_to_assets(convert_to_shares(x)) <= x` for all
  valid `x`, and that total rewards claimed never exceed total rewards funded.

---

## Residual risks

| Risk | Current status |
|---|---|
| No on-chain multisig for owner | Owner is a single key; multisig recommended before mainnet |
| No upgrade timelock | Upgrades are instant once the owner calls `upgrade`; a timelock contract is recommended |
| Single-borrower concentration | All lending exposure is to one address; credit risk is not diversified |
| Reward pool not automatically refilled | Manual `fund_rewards` required; pool exhaustion stops reward payments |
