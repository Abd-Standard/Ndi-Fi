# Stellar Contract Storage Layout

Every Soroban entry lives in one of three tiers: **instance**, **persistent**, or **temporary**.
This document lists every `DataKey` variant and library-owned key for each contract, its tier,
the TTL policy the code applies to it, and its approximate encoded size.

---

## Background: storage tiers

| Tier | Lifetime | Charged as | Survives contract archive? |
|---|---|---|---|
| Instance | Lives and expires with the contract instance itself | Part of instance rent | Yes — restored together with the instance |
| Persistent | Independent TTL, archived when it expires | Per-entry rent | Yes — `stellar contract restore` per key |
| Temporary | Auto-deleted when TTL reaches 0 | Per-entry rent (cheap) | No — gone forever once expired |

Soroban measures TTL in **ledgers**. At roughly 5 seconds per ledger, `17 280 ledgers ≈ 1 day`.
All three contracts share the same constants:

```
DAY_IN_LEDGERS            = 17 280
INSTANCE_TTL_THRESHOLD    = 7  × DAY_IN_LEDGERS   ≈  7 days
INSTANCE_TTL_EXTEND_TO    = 30 × DAY_IN_LEDGERS   ≈ 30 days
PERSISTENT_TTL_THRESHOLD  = 30 × DAY_IN_LEDGERS   ≈ 30 days
PERSISTENT_TTL_EXTEND_TO  = 90 × DAY_IN_LEDGERS   ≈ 90 days
```

The extend constants apply to `extend_ttl(threshold, extend_to)`: the runtime only extends the TTL
if it has fallen below `threshold`, and it extends it to `extend_to`.  NdiLending omits
`PERSISTENT_TTL_*` constants because it has no per-user persistent keys of its own.

---

## NdiToken (`ndi_token`)

Source: `stellar/contracts/ndi_token/src/contract.rs`

### Contract-defined keys

| DataKey variant | Tier | TTL policy | Approx size | Notes |
|---|---|---|---|---|
| `RewardInfo(Address)` | **Persistent** | Threshold 30 d → extend to 90 d. Extended on every write and on reads that find a value. | ~72 bytes (`u64` + `i128` + `u32` = 28 bytes value, plus key overhead) | One entry per address that has ever received a reward. Created on first `distribute_reward(s)` call to that address. |
| `PendingAdmin` | **Temporary** | Threshold 30 d → extend to 90 d (applied at write time). Removed on `accept_admin`. | ~32 bytes (one `Address`) | Holds the address proposed by `propose_admin`. Stored in temporary storage so it disappears automatically if the proposal is never accepted and the TTL lapses. |

### Library-owned instance keys

The following keys are written into instance storage by the OpenZeppelin Stellar library crates.
They share the instance TTL (extended to 30 days whenever any contract function calls
`extend_instance`).

| Key | Library crate | Purpose |
|---|---|---|
| `Owner` | `stellar-access` / `ownable` | Current contract owner address |
| `Paused` | `stellar-contract-utils` / `pausable` | Boolean pause flag |
| `WasmHash` | `stellar-contract-utils` / `upgradeable` | Current WASM hash (implicit in Soroban instance) |
| `Cap` | `stellar-tokens` / `capped` | Hard supply cap (`MAX_SUPPLY`) |
| `TotalSupply` | `stellar-tokens` / `total_supply` | Running total supply |
| `Metadata` (name, symbol, decimals) | `stellar-tokens` / `fungible::Base` | Token metadata |
| `Balance(Address)` | `stellar-tokens` / `fungible::Base` | Per-account token balance |
| `Allowance(Address, Address)` | `stellar-tokens` / `fungible::Base` | Per-spender allowance |

> **Note:** `Balance` and `Allowance` entries are written to instance storage by the upstream
> `stellar-tokens` crate. Their TTL is therefore tied to the instance TTL, not to a per-entry
> persistent TTL. Inactive accounts do not keep the instance alive on their own; the protocol
> must call `extend_instance` regularly (which it does on every mutating call).

---

## NdiLending (`ndi_lending`)

Source: `stellar/contracts/ndi_lending/src/contract.rs`

### Contract-defined keys

| DataKey variant | Tier | TTL policy | Approx size | Notes |
|---|---|---|---|---|
| `Config` | **Instance** | Extended to 30 d (threshold 7 d) on every mutating call via `extend_instance`. | ~100 bytes (`i128` × 3 + `Option<Address>` + `DebtState`) | Packs `deposit_cap`, `interest_rate`, `borrower`, and the full `DebtState` (`amount: i128`, `last_accrual: u64`) into a single instance entry. One key instead of four reduces rent. |
| `PendingAdmin` | **Instance** | Same as `Config` — expires with the instance. | ~32 bytes (one `Address`) | Holds the address awaiting acceptance of a two-step admin transfer. Instance tier is used here (not temporary) because the admin hand-off window is not intended to expire on its own; the owner can always call `set_admin` to bypass it. |

### Library-owned instance keys

| Key | Library crate | Purpose |
|---|---|---|
| `Owner` | `stellar-access` / `ownable` | Current contract owner address |
| `Paused` | `stellar-contract-utils` / `pausable` | Boolean pause flag |
| `Asset` | `stellar-tokens` / `vault` | Underlying SEP-41 asset address |
| `DecimalsOffset` | `stellar-tokens` / `vault` | Virtual share offset (`DECIMALS_OFFSET = 0`) |
| `TotalSupply` | `stellar-tokens` / `total_supply` | Running total of vault shares |
| `Metadata` (name, symbol, decimals) | `stellar-tokens` / `fungible::Base` | Share token metadata |
| `Balance(Address)` | `stellar-tokens` / `fungible::Base` | Per-account share balance |
| `Allowance(Address, Address)` | `stellar-tokens` / `fungible::Base` | Per-spender share allowance |

---

## NdiStaking (`ndi_staking`)

Source: `stellar/contracts/ndi_staking/src/contract.rs`

### Contract-defined keys

| DataKey variant | Tier | TTL policy | Approx size | Notes |
|---|---|---|---|---|
| `Config` | **Instance** | Extended to 30 d (threshold 7 d) on every mutating call. | ~160 bytes (two `Address` values + `i128` × 3 + `u64`) | Immutable after construction. Packed with the two token addresses and all numeric parameters to avoid four separate instance reads per call. |
| `TotalStaked` | **Instance** | Same as `Config`. | ~16 bytes (`i128`) | Rolling sum of all active stakes. Instance tier is correct: it changes on every stake/unstake and must always be live. |
| `Stake(Address)` | **Persistent** | Threshold 30 d → extend to 90 d. Extended on every read and write. | ~80 bytes (`PackedStake`: two `i128`, one `u64`, one `Option<u64>`) | One entry per active staker. Created by `stake`, removed by `unstake` and `emergency_withdraw`. Because stakes can be open for many months (or indefinitely), persistent storage with a long TTL is the correct tier. |
| `PendingAdmin` | **Instance** | Extended to 30 d (threshold 7 d) on every mutating call. | ~32 bytes (one `Address`) | Like NdiLending, the admin hand-off is not meant to auto-expire, so instance storage is used. The entry is cleared by `accept_admin`, `set_admin`, and `transfer_ownership`. |
| `PendingUnstake(Address)` | **Temporary** | Threshold 30 d → extend to 90 d (applied at write time). Removed by `unstake`, `emergency_withdraw` (via `remove_stake`). | ~8 bytes (`u64` timestamp) | Marks that a user has entered the unstake cooldown. Temporary storage is intentional: the cooldown window is short (seconds to weeks), and if the entry expires before `unstake` is called the contract falls back to `stake.unstake_requested_at` from the persistent `Stake` entry. Using temporary here avoids paying for a persistent entry for every cooldown request. |

### Library-owned instance keys

| Key | Library crate | Purpose |
|---|---|---|
| `Owner` | `stellar-access` / `ownable` | Current contract owner address |
| `Paused` | `stellar-contract-utils` / `pausable` | Boolean pause flag |

---

## Why PendingAdmin and PendingUnstake use their tiers

### `PendingAdmin` — instance storage (NdiLending, NdiStaking)

An admin hand-off is a critical governance action. If the pending-admin entry expired automatically,
a slow recipient could find the transfer silently cancelled, leaving the contract in a state where
the outgoing owner has mentally handed over control but technically still owns it. Using instance
storage means the entry persists as long as the contract itself does. The outgoing owner retains
`set_admin` to cancel or override the transfer at any time.

### `PendingAdmin` — temporary storage (NdiToken)

NdiToken takes the opposite design choice: `propose_admin` stores the pending address in
**temporary** storage. This creates a natural deadline — if the proposed admin does not call
`accept_admin` before the TTL lapses, the proposal is voided automatically. The outgoing owner
must re-propose. This is a stricter governance posture appropriate for the token contract, where
an indefinitely pending admin proposal would represent a persistent governance risk.

### `PendingUnstake(Address)` — temporary storage (NdiStaking)

The unstake cooldown is a short window (configurable, typically days to weeks). Once `unstake` or
`emergency_withdraw` is called, the entry is no longer needed. Temporary storage is cheaper than
persistent for entries with a known short lifetime. If the temporary entry expires before the user
calls `unstake`, the code has a fallback: `unstake` reads `stake.unstake_requested_at` from the
persistent `Stake` entry, which also records the cooldown start time. No user funds are at risk
from TTL expiry of `PendingUnstake`.

---

## Upgrade compatibility

Adding new `DataKey` variants is always safe. Removing, renaming, or changing the value type of an
existing key requires a migration plan. See [STORAGE_LAYOUT compatibility policy](../STORAGE_LAYOUT.md)
and [MIGRATION.md](MIGRATION.md) for the procedure.
