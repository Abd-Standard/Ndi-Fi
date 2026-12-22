# Protocol Incident Runbook

This runbook covers pausing contracts, performing upgrades, transferring admin roles, and handling incidents. It is written for operators with owner-level access to the deployed contracts.

---

## Prerequisites

- Stellar CLI `28.1.0` installed and on `$PATH`
- Owner identity loaded: `stellar keys ls` should show the owner key
- Deployment addresses available in `stellar/deployments/testnet.json` (or the relevant network file)
- Local clone up to date: `git pull upstream main`

Set environment variables for the session:

```bash
export NETWORK=testnet
export RPC_URL=https://soroban-testnet.stellar.org
export NETWORK_PASSPHRASE="Test SDF Network ; September 2015"

# Load contract IDs from the deployment file
export TOKEN_ID=$(jq -r '.ndi_token' stellar/deployments/testnet.json)
export LENDING_ID=$(jq -r '.ndi_lending' stellar/deployments/testnet.json)
export STAKING_ID=$(jq -r '.ndi_staking' stellar/deployments/testnet.json)
```

---

## Pausing and unpausing contracts

All three Ndi-Fi contracts (`NdiToken`, `NdiLending`, `NdiStaking`) expose `pause` and `unpause`.
Only the owner can call them. Each section below gives the CLI commands and lists exactly which
functions are blocked and which remain available.

---

### NdiToken

**Who holds the key:** the address stored as `owner` in the NdiToken instance. Retrieve it with:

```bash
stellar contract invoke \
  --id "$TOKEN_ID" \
  --source owner \
  --network "$NETWORK" \
  -- get_owner
```

**Pause:**

```bash
stellar contract invoke \
  --id "$TOKEN_ID" \
  --source owner \
  --network "$NETWORK" \
  -- pause \
  --caller "$OWNER_ADDRESS"
```

**Check paused status:**

```bash
stellar contract invoke \
  --id "$TOKEN_ID" \
  --source owner \
  --network "$NETWORK" \
  -- paused
```

**Unpause:**

```bash
stellar contract invoke \
  --id "$TOKEN_ID" \
  --source owner \
  --network "$NETWORK" \
  -- unpause \
  --caller "$OWNER_ADDRESS"
```

**Functions blocked while paused:**

| Function | Why blocked |
|---|---|
| `transfer` | `#[when_not_paused]` on the SEP-41 transfer implementation |
| `transfer_from` | `#[when_not_paused]` on the SEP-41 transfer_from implementation |
| `burn` | `#[when_not_paused]` |
| `burn_from` | `#[when_not_paused]` |
| `mint` | `#[when_not_paused]` |
| `distribute_reward` | `#[when_not_paused]` |
| `distribute_rewards` | `#[when_not_paused]` |

**Functions that still work while paused:**

| Function | Notes |
|---|---|
| `balance`, `total_supply`, `decimals`, `name`, `symbol`, `allowance` | Read-only SEP-41 views |
| `last_reward_at`, `reward_info` | Read-only reward metadata |
| `max_supply`, `remaining_supply` | Constant/computed reads |
| `pending_admin` | Read-only governance view |
| `propose_admin`, `accept_admin`, `set_admin`, `transfer_ownership` | Admin transfer is not gated by pause |
| `upgrade` | Upgrades are not gated by pause; operator should pause before upgrading, then unpause after |
| `recover_tokens` | Emergency token recovery is not gated by pause |

---

### NdiLending

**Who holds the key:** the address stored as `owner` in the NdiLending instance:

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- get_owner
```

**Pause:**

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- pause \
  --caller "$OWNER_ADDRESS"
```

**Check paused status:**

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- paused
```

**Unpause:**

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- unpause \
  --caller "$OWNER_ADDRESS"
```

**Functions blocked while paused:**

| Function | Why blocked |
|---|---|
| `deposit` | `#[when_not_paused]`; `max_deposit` also returns 0 while paused |
| `mint` (share mint) | `#[when_not_paused]`; `max_mint` also returns 0 while paused |
| `withdraw` | `#[when_not_paused]`; `max_withdraw` also returns 0 while paused |
| `redeem` | `#[when_not_paused]`; `max_redeem` also returns 0 while paused |
| `borrow` | `#[when_not_paused]` |

**Functions that still work while paused:**

| Function | Notes |
|---|---|
| `repay` | Deliberately not paused; borrower must always be able to repay debt |
| `emergency_withdraw` | Requires pause (`#[when_paused]`); owner can sweep idle assets to a safe address |
| `total_assets`, `available_liquidity`, `total_debt`, `utilization`, `interest_rate`, `deposit_cap`, `borrower` | Read-only views |
| `convert_to_shares`, `convert_to_assets`, `preview_deposit`, `preview_mint`, `preview_withdraw`, `preview_redeem` | Read-only vault maths |
| `set_interest_rate`, `set_deposit_cap`, `set_borrower` | Owner configuration; not gated by pause |
| `propose_admin`, `accept_admin`, `set_admin`, `transfer_ownership` | Admin transfer is not gated by pause |
| `upgrade` | Not gated by pause |

---

### NdiStaking

**Who holds the key:** the address stored as `owner` in the NdiStaking instance:

```bash
stellar contract invoke \
  --id "$STAKING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- get_owner
```

**Pause:**

```bash
stellar contract invoke \
  --id "$STAKING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- pause \
  --caller "$OWNER_ADDRESS"
```

**Check paused status:**

```bash
stellar contract invoke \
  --id "$STAKING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- paused
```

**Unpause:**

```bash
stellar contract invoke \
  --id "$STAKING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- unpause \
  --caller "$OWNER_ADDRESS"
```

**Functions blocked while paused:**

| Function | Why blocked |
|---|---|
| `stake` | `#[when_not_paused]` |
| `claim` | `#[when_not_paused]` |
| `request_unstake` | `#[when_not_paused]` |
| `unstake` | `#[when_not_paused]` |

**Functions that still work while paused:**

| Function | Notes |
|---|---|
| `emergency_withdraw` | Not gated by pause; users can always recover staked LP tokens (rewards are forfeited) |
| `fund_rewards` | Anyone can still top up the reward pool while paused |
| `pending_rewards`, `get_stake`, `total_staked`, `reward_pool`, `config`, `pending_admin` | Read-only views |
| `propose_admin`, `accept_admin`, `set_admin`, `transfer_ownership` | Admin transfer is not gated by pause |
| `upgrade` | Not gated by pause |

---

## Emergency withdrawal

Use `emergency_withdraw` only while the contract is paused and you need to recover idle assets.

```bash
# Withdraw all idle assets from NdiLending to a safe address
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- emergency_withdraw \
  --to "$SAFE_ADDRESS"
```

For `NdiStaking`, `emergency_withdraw` returns a user's staked LP tokens at any time (even while paused) and forfeits unclaimed rewards. This is a user-facing function, not an owner function.

---

## Upgrade procedure

All contracts use OpenZeppelin's `Upgradeable` module. Upgrades are owner-only and in-place (state is preserved).

### 1. Build the new WASM

```bash
cd stellar
cargo test --locked        # must pass before upgrading
stellar contract build
```

Output files are in `stellar/target/wasm32v1-none/release/`.

### 2. Upload the WASM to the network

```bash
stellar contract upload \
  --source owner \
  --network "$NETWORK" \
  --wasm stellar/target/wasm32v1-none/release/ndi_lending.wasm
```

The command prints a WASM hash. Save it:

```bash
export NEW_WASM_HASH=<hash printed above>
```

### 3. Pause the contract (recommended)

Pausing prevents user transactions from landing mid-upgrade:

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- pause \
  --caller "$OWNER_ADDRESS"
```

### 4. Invoke the upgrade

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- upgrade \
  --new_wasm_hash "$NEW_WASM_HASH" \
  --operator "$OWNER_ADDRESS"
```

### 5. Verify the upgrade

Call a view function and confirm it behaves as expected with the new logic. If the new version exposes a `version()` function, call it now.

### 6. Unpause

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- unpause \
  --caller "$OWNER_ADDRESS"
```

### 7. Update deployment records

Update `stellar/deployments/<network>.json` if the WASM hash changed, commit, and push.

---

## Admin transfer

Ownership transfer is two-step (OpenZeppelin `Ownable`). The current owner initiates; the new owner must accept.

### Step 1 — Initiate transfer (current owner)

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- transfer_ownership \
  --new_owner "$NEW_OWNER_ADDRESS"
```

### Step 2 — Accept transfer (new owner)

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source new-owner \
  --network "$NETWORK" \
  -- accept_ownership
```

### Verify

```bash
stellar contract invoke \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  -- get_owner
```

Repeat for all three contracts (`TOKEN_ID`, `LENDING_ID`, `STAKING_ID`).

---

## Communication and disclosure

| Severity | Description | Response time |
|---|---|---|
| Critical | Funds at risk, active exploit | Pause immediately, notify team within 15 minutes |
| High | Degraded functionality, no immediate fund loss | Assess within 1 hour |
| Low | UI errors, minor bugs | Standard issue tracker |

**On a critical or high incident:**

1. Pause the affected contract(s) immediately using the steps above.
2. Notify the core team on the internal incident channel with: timestamp, affected contract(s), observed behavior, and transaction ID if known.
3. Do not publicly disclose exploit details until a fix is deployed and verified.
4. Post a brief status update on the official communication channel (e.g., Discord or X/Twitter): *"We have paused [contract] as a precaution while investigating an issue. Funds are safe. We will update shortly."*
5. After resolution, publish a post-mortem using the template below.

---

## TTL expiry and restoring archived entries

Soroban charges rent for on-chain storage. If a contract stops receiving calls its TTL counts down
to zero and the contract is **archived**: it becomes non-callable until an operator explicitly
restores it. Persistent-tier entries (e.g. individual stake records or reward-info records) have
their own TTLs and can be archived independently of the contract instance.

**Key TTL constants (same for all three contracts):**

| Constant | Ledgers | Approximate wall-clock time |
|---|---|---|
| `INSTANCE_TTL_THRESHOLD` | 120 960 (7 × 17 280) | 7 days |
| `INSTANCE_TTL_EXTEND_TO` | 518 400 (30 × 17 280) | 30 days |
| `PERSISTENT_TTL_THRESHOLD` | 518 400 (30 × 17 280) | 30 days |
| `PERSISTENT_TTL_EXTEND_TO` | 1 555 200 (90 × 17 280) | 90 days |

Every mutating call extends the instance TTL to 30 days. Normal protocol usage keeps contracts
alive automatically. Persistent user entries are extended to 90 days on every read or write to
that entry.

**Responsibility:** The protocol operator is responsible for keeping contracts alive during low-
traffic periods. Recommend a weekly keeper job that calls a cheap read (e.g. `total_staked()`)
on each contract to prevent instance archival.

---

### Check the current TTL of a contract instance

```bash
# Using the Stellar CLI to inspect a contract's ledger entry
stellar contract inspect \
  --id "$LENDING_ID" \
  --network "$NETWORK"
```

Alternatively, query the instance TTL via the RPC directly:

```bash
curl -s "$RPC_URL" \
  -H 'Content-Type: application/json' \
  -d "{
    \"jsonrpc\": \"2.0\",
    \"id\": 1,
    \"method\": \"getLedgerEntries\",
    \"params\": {
      \"keys\": [\"$(stellar contract id encode --id $LENDING_ID --network $NETWORK)\"]
    }
  }" | jq '.result.entries[0].liveUntilLedgerSeq'
```

Compare the returned `liveUntilLedgerSeq` against the current ledger from:

```bash
stellar network status --network "$NETWORK" | grep ledger
```

---

### Restore an archived contract instance

If a contract's instance has been archived, no contract calls will succeed until it is restored.

```bash
# Restore NdiLending instance (repeat for TOKEN_ID and STAKING_ID as needed)
stellar contract restore \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK"
```

After restore, extend the TTL immediately so the contract does not archive again shortly:

```bash
stellar contract extend \
  --id "$LENDING_ID" \
  --source owner \
  --network "$NETWORK" \
  --ledgers-to-extend 518400
```

`518400` is `INSTANCE_TTL_EXTEND_TO` (≈ 30 days). Adjust to a larger value if you want a longer
buffer.

---

### Restore an archived persistent entry

Persistent entries (`Stake(Address)`, `RewardInfo(Address)`) can be archived independently if the
account that owns them has not interacted in over 90 days. When this happens, calls that read that
entry fail until the entry is restored.

Identify the archived key using `stellar contract read` or the RPC `getLedgerEntries` method, then
restore:

```bash
# Restore a specific persistent entry by its XDR-encoded key
stellar contract restore \
  --id "$STAKING_ID" \
  --source owner \
  --network "$NETWORK" \
  --key-xdr "<base64-encoded LedgerKey XDR>"
```

To obtain the encoded key for a known `DataKey` variant, use `stellar contract invoke` to call a
view that reads that key (the CLI will print the ledger footprint, which includes the key XDR), or
use the Stellar Laboratory to construct it manually.

After restore, the entry's TTL is set to the minimum. Extend it:

```bash
stellar contract extend \
  --id "$STAKING_ID" \
  --source owner \
  --network "$NETWORK" \
  --key-xdr "<base64-encoded LedgerKey XDR>" \
  --ledgers-to-extend 1555200
```

`1555200` is `PERSISTENT_TTL_EXTEND_TO` (≈ 90 days).

---

### Temporary entries

Temporary entries (`PendingUnstake(Address)` in NdiStaking, `PendingAdmin` in NdiToken) are
**permanently deleted** when their TTL reaches zero. They cannot be restored. The contracts handle
this gracefully:

- `PendingUnstake` expiry: `unstake` falls back to `stake.unstake_requested_at` from the
  persistent `Stake` entry. No user action is needed; the unstake flow continues normally.
- `PendingAdmin` expiry in NdiToken: the admin proposal is silently cancelled. The owner must
  call `propose_admin` again to restart the two-step transfer.

---

### Preventing archival: keeper job

To keep all three contracts alive during low-traffic periods, run the following script on a cron
(weekly minimum; daily recommended):

```bash
#!/usr/bin/env bash
# keep-alive.sh — extend TTLs for all Ndi-Fi Stellar contracts
set -euo pipefail

NETWORK="${NETWORK:-testnet}"
KEEPER_IDENTITY="${KEEPER_IDENTITY:-keeper}"

for CONTRACT_ID in "$TOKEN_ID" "$LENDING_ID" "$STAKING_ID"; do
  stellar contract extend \
    --id "$CONTRACT_ID" \
    --source "$KEEPER_IDENTITY" \
    --network "$NETWORK" \
    --ledgers-to-extend 518400
  echo "Extended TTL for $CONTRACT_ID"
done
```

The keeper identity only needs enough XLM to pay the transaction fee; it does not need owner
privileges.

---

## Post-incident review template

```markdown
## Incident: <short title>

**Date:** YYYY-MM-DD  
**Severity:** Critical / High / Low  
**Duration:** HH:MM  
**Contracts affected:** NdiToken / NdiLending / NdiStaking  

### Summary
One-paragraph description of what happened, what was affected, and the outcome.

### Timeline
| Time (UTC) | Event |
|---|---|
| HH:MM | Incident detected |
| HH:MM | Contract paused |
| HH:MM | Root cause identified |
| HH:MM | Fix deployed |
| HH:MM | Contract unpaused |

### Root cause
Explain the technical cause.

### Impact
Describe user-visible impact (e.g., deposits blocked for N hours, no funds lost).

### Resolution
What was changed and how the fix was verified.

### Action items
| Item | Owner | Due date |
|---|---|---|
| Add test for root-cause scenario | | |
| Update runbook | | |
```
