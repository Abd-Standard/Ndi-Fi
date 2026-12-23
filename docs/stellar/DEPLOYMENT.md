# Stellar Deployment Guide

This guide covers deploying the three Ndi-Fi Soroban contracts—`ndi_token`, `ndi_lending`, and `ndi_staking`—to Stellar testnet and mainnet, upgrading them, and transferring admin ownership.

---

## Prerequisites

| Tool | Pinned version | Install |
|---|---|---|
| Rust + `cargo` | 1.76 (see `stellar/rust-toolchain.toml`) | `rustup` |
| `wasm32v1-none` target | — | `rustup target add wasm32v1-none` |
| Stellar CLI (`stellar`) | 20.x (pin the exact version you build with, e.g. `cargo install stellar-cli --version 20.0.0 --locked`) | `cargo install` |
| `jq` | any | system package manager |

The deploy script hard-fails with a clear error if `stellar` is not in `PATH`.

---

## Reproducible builds

Published `.wasm` artifacts must be reproducible so they can be verified byte-for-byte against the on-chain contract code. Reproducibility depends on three things: a pinned toolchain, a locked dependency graph, and a deterministic build command.

### Pinned toolchain and dependencies

- **Rust toolchain** — pinned in `stellar/rust-toolchain.toml`. `rustup` selects it automatically when you run any `cargo` command inside `stellar/`. Do not override it with `RUSTUP_TOOLCHAIN`.
- **Dependencies** — `stellar/Cargo.lock` is committed and must stay in sync with `Cargo.toml`. Always build with `--locked` so Cargo refuses to update the lockfile; any dependency change must be committed together with the regenerated `Cargo.lock`.
- **Stellar CLI** — record the exact version used for a release build (`stellar --version`) alongside the digest. Different CLI versions can produce different WASM.

### Build command

From the repository root:

```bash
cd stellar
cargo build \
  --locked \
  --release \
  --target wasm32v1-none \
  --workspace
```

The artifacts are written to `stellar/target/wasm32v1-none/release/`:

- `ndi_token.wasm`
- `ndi_lending.wasm`
- `ndi_staking.wasm`

`stellar contract build` runs the same underlying `cargo build` with the pinned target; the explicit command above is preferred for release artifacts because `--locked` guarantees the lockfile is not modified.

### Recording and verifying WASM digests

The expected digests for the current release are stored in `stellar/deployments/wasm-digests.txt`, one line per contract in the form `<sha256>  <contract>.wasm` (the format produced by `sha256sum`).

Generate the digest file after a clean build:

```bash
cd stellar
cargo build --locked --release --target wasm32v1-none --workspace
(cd target/wasm32v1-none/release && \
  sha256sum ndi_token.wasm ndi_lending.wasm ndi_staking.wasm) \
  > deployments/wasm-digests.txt
```

Verify a build against the recorded digests:

```bash
cd stellar
cargo build --locked --release --target wasm32v1-none --workspace
(cd target/wasm32v1-none/release && \
  sha256sum -c ../../../deployments/wasm-digests.txt)
```

`sha256sum -c` prints `OK` for each artifact and exits non-zero if any byte differs. CI runs exactly this check on every pull request that touches `stellar/`; a mismatch means either the lockfile/toolchain drifted or the recorded digest is stale and must be updated deliberately in the same change.

When publishing a deployment, commit the updated `stellar/deployments/wasm-digests.txt` together with the deployment JSON so the deployed bytecode can be traced back to a reproducible build.
=======

---

## Repository layout

```
stellar/
├── Cargo.toml                  # workspace
├── rust-toolchain.toml         # pinned toolchain
├── scripts/
│   └── deploy_testnet.sh       # one-command testnet deploy
├── deployments/
│   ├── testnet.json            # written by deploy_testnet.sh
│   └── wasm-digests.txt        # sha256 digests of the release .wasm artifacts
└── contracts/
    ├── ndi_token/
    ├── ndi_lending/
    └── ndi_staking/
```

---

## Testnet deployment

### Quick start

```bash
# From the repo root
./stellar/scripts/deploy_testnet.sh
```

The script:

1. Creates (or reuses) a Stellar CLI identity named `ndi-deployer`.
2. Funds it via Friendbot (safe to repeat; silently skips if already funded).
3. Builds all contracts with `stellar contract build`.
4. Deploys `ndi_token`, `ndi_lending`, and `ndi_staking` with constructor arguments.
5. Writes contract IDs and deployer information to `stellar/deployments/testnet.json`.
6. Prints the `fund_rewards` command you need to run before staking rewards work.

### Output file

After a successful deploy, `stellar/deployments/testnet.json` contains:

```json
{
  "network": "testnet",
  "deployed_at": "2025-01-15T10:30:00Z",
  "deployer": "GABCDE...",
  "contracts": {
    "ndi_token":   "CABC...",
    "ndi_lending": "CDEF...",
    "ndi_staking": "CGHI..."
  },
  "assets": {
    "lending_asset": "CJKL...",
    "lp_token":      "CMNO..."
  }
}
```

This file contains only public data (contract IDs and public keys). Secret keys are never written to disk by the script; they live in the Stellar CLI config directory (`~/.config/stellar` by default).

### Environment variable overrides

All defaults can be overridden without editing the script. Every override is listed below with its default value:

| Variable | Default | Description |
|---|---|---|
| `NETWORK` | `testnet` | Target network passed to the Stellar CLI (`testnet` or `mainnet`) |
| `STELLAR_IDENTITY` | `ndi-deployer` | CLI identity name used as the deployer/source account |
| `LENDING_ASSET_ID` | Native XLM SAC (resolved for the target network) | SEP-41 asset contract ID for the lending vault. Override to use a custom USDC or other asset |
| `LP_TOKEN_ID` | Testnet placeholder `NDILP` | SEP-41 LP token contract ID to stake. Override to point at a real Soroswap pair LP token |
| `DEPOSIT_CAP` | 100,000 units (in stroops) | Lending deposit cap |
| `INTEREST_RATE` | `500000` (5% APR) | Borrower APR, scaled by 1e7 |
| `REWARD_RATE` | `1000000` (10% APR) | Staking APR, scaled by 1e7 |
| `MIN_STAKE` | 1 unit | Minimum staking amount in stroops |
| `MAX_STAKE` | 1,000,000 units | Maximum staking amount in stroops |
| `COOLDOWN_SECONDS` | `1814400` (21 days) | Unstake cooldown |
| `DEPLOYMENTS_FILE` | `stellar/deployments/testnet.json` | Path where the deployment JSON is written |

**Rate scaling:** a rate of `1_000_000` means 10% APR (`1_000_000 / 10_000_000 = 10%`). The scale factor is 1e7, so 100% APR = `10_000_000`.

**Stroop conversion:** 1 unit = 10,000,000 stroops (Stellar uses 7 decimal places).

Example—deploy with a custom asset and 8% interest rate:

```bash
LENDING_ASSET_ID=CXYZ... \
INTEREST_RATE=800000 \
./stellar/scripts/deploy_testnet.sh
```

Example—deploy against a custom USDC asset and a Soroswap pair LP token:

```bash
LENDING_ASSET_ID=<USDC_SAC_CONTRACT_ID> \
LP_TOKEN_ID=<SOROSWAP_PAIR_LP_CONTRACT_ID> \
./stellar/scripts/deploy_testnet.sh
```

### Dry-run / validate mode

Before running a real deployment, use the script's validation mode to check your inputs without touching the network:

```bash
# Validate the default configuration
./stellar/scripts/deploy_testnet.sh --dry-run

# Validate a custom configuration (all overrides are checked)
LENDING_ASSET_ID=<USDC_SAC_CONTRACT_ID> \
LP_TOKEN_ID=<SOROSWAP_PAIR_LP_CONTRACT_ID> \
INTEREST_RATE=800000 \
./stellar/scripts/deploy_testnet.sh --validate
```

`--dry-run` and `--validate` are equivalent. In this mode the script:

1. Checks that the `stellar` CLI is available in `PATH`.
2. Checks that every required input is present and well-formed (contract IDs look like valid `C...` StrKey addresses, numeric parameters are positive integers, rates are within the 1e7 scale, `MIN_STAKE <= MAX_STAKE`).
3. Prints the resolved configuration (every variable and its effective value, including defaults) so you can confirm the overrides took effect.
4. Exits without building, funding, or deploying anything.

**Fail-fast behavior:** if a required input is missing or invalid, the script exits immediately with a non-zero status and a clear message naming the offending variable and the expected format, for example:

```
error: LENDING_ASSET_ID must be a valid contract ID (starts with 'C', 56 characters)
error: LP_TOKEN_ID must be a valid contract ID (starts with 'C', 56 characters)
error: INTEREST_RATE must be a positive integer (got 'abc')
```

No partial state is created and nothing is written to `stellar/deployments/`. Always run `--dry-run` with your intended overrides before a real testnet or mainnet deployment, and include it in CI (see `.github/workflows/` for the sandbox validation job).

### Identities and funding

The Stellar CLI stores identities (key pairs) in `~/.config/stellar/identity/`. The script uses the identity name set in `STELLAR_IDENTITY` (default: `ndi-deployer`).

- If the identity does not exist, the script generates one automatically.
- It then calls Friendbot to fund the account with testnet XLM.
- Only the public key is printed to the console; the secret key is never displayed or logged.

To inspect the deployer's public key manually:

```bash
stellar keys public-key ndi-deployer
```

To list all identities:

```bash
stellar keys ls
```

---

## Funding the staking reward pool

After deployment, the staking contract starts with an empty reward pool. Users who stake will receive no rewards until it is funded. The deploy script prints the exact command:

```bash
stellar contract invoke \
  --id <NDI_STAKING_ID> \
  --source-account ndi-deployer \
  --network testnet \
  -- fund_rewards \
     --from <DEPLOYER_ADDRESS> \
     --amount <STROOPS>
```

Anyone can call `fund_rewards`; it is not restricted to the owner. The NDI token balance of the staking contract is the reward pool.

---

## Verifying a deployment

Check each contract is live and readable:

```bash
# NdiToken metadata
stellar contract invoke --id <NDI_TOKEN> \
  --source-account ndi-deployer --network testnet \
  -- name

# NdiToken supply
stellar contract invoke --id <NDI_TOKEN> \
  --source-account ndi-deployer --network testnet \
  -- total_supply

# NdiLending deposit cap
stellar contract invoke --id <NDI_LENDING> \
  --source-account ndi-deployer --network testnet \
  -- deposit_cap

# NdiStaking config
stellar contract invoke --id <NDI_STAKING> \
  --source-account ndi-deployer --network testnet \
  -- config
```

---

## Mainnet deployment checklist

Do not run the deploy script against mainnet without completing every item on this checklist. Each section lists the manual steps and the approvals required before moving to the next stage.

### 1. Before deploying

- [ ] All three contracts are tested with `cargo test` in the workspace.
- [ ] An external security audit has been completed or is in progress; findings are addressed.
- [ ] The deployer identity is backed by a hardware wallet (Ledger or similar). Never use a hot key for mainnet.
- [ ] The initial owner address is a multi-signature account. The deployer should transfer ownership immediately after deployment (see [Admin transfer](#admin-transfer)).
- [ ] `DEPOSIT_CAP`, `INTEREST_RATE`, `REWARD_RATE`, `COOLDOWN_SECONDS` have been reviewed by the team and reflect the intended launch parameters (see [Initial parameter tables](#initial-parameter-tables)).
- [ ] `LENDING_ASSET_ID` and `LP_TOKEN_ID` are confirmed mainnet contract addresses.
- [ ] The reward pool top-up amount is calculated and held ready.
- [ ] A monitoring setup (Horizon event subscription or similar) is in place for `Borrowed`, `Repaid`, `Staked`, and `Unstaked` events.

### 2. WASM digest verification

The bytecode deployed to mainnet must match a reproducible build whose digests have been reviewed and approved. Do not deploy until this section is complete.

- [ ] Check out the exact release commit/tag that will be deployed.
- [ ] Confirm the `wasm-digest` CI workflow passed for that commit. The workflow runs the same `sha256sum -c` check described in [Recording and verifying WASM digests](#recording-and-verifying-wasm-digests) and publishes the resulting digests as its output. Open the workflow run for the release commit in the repository's **Actions → wasm-digest** tab and record the run URL and the digests it printed.
- [ ] Rebuild locally from the same commit with the pinned toolchain and `--locked`:

  ```bash
  cd stellar
  cargo build --locked --release --target wasm32v1-none --workspace
  ```

- [ ] Verify the local build against the committed digest file, `stellar/deployments/wasm-digests.txt`:

  ```bash
  (cd stellar/target/wasm32v1-none/release && \
    sha256sum -c ../../../deployments/wasm-digests.txt)
  ```

  Every line must print `OK`. If any digest differs, stop: the build is not reproducible or the digest file is stale. Do not proceed until the discrepancy is explained and the digest file is updated in a reviewed change.
- [ ] Confirm the digests in `stellar/deployments/wasm-digests.txt` match the digests reported by the `wasm-digest` workflow output for the release commit, and record the `stellar --version` used for the build alongside them.
- [ ] After deployment, confirm the on-chain WASM hash for each contract matches the uploaded artifact (see [After deploying](#4-after-deploying)).

### 3. Owner multisig approval

Ownership of all three contracts must end up with a multi-signature account controlled by the team. The deployer key is only used to deploy and to hand over ownership.

- [ ] The multisig account is created on mainnet with the agreed signer set and threshold (e.g. 2-of-3 or 3-of-5). Record the multisig public key and signer list in the deployment notes.
- [ ] The multisig signers have reviewed and approved the initial parameter tables below and the WASM digests from section 2.
- [ ] The deployer identity is funded only with the XLM needed for deployment and ownership transfer.
- [ ] Immediately after deployment, each contract's ownership is transferred to the multisig (see [Admin transfer](#admin-transfer)). Each `transfer_ownership` call must be approved by the required signers.
- [ ] Verify `owner` returns the multisig address on all three contracts:

  ```bash
  for id in <NDI_TOKEN> <NDI_LENDING> <NDI_STAKING>; do
    stellar contract invoke --id "$id" \
      --source-account ndi-mainnet-deployer --network mainnet \
      -- owner
  done
  ```

- [ ] Confirm the deployer key can no longer call owner-only functions (`mint`, `pause`, `upgrade`, `set_borrower`, `set_interest_rate`, `set_deposit_cap`, `emergency_withdraw`).

### 4. Initial parameter tables

Record the values actually used for the mainnet deployment. All amounts are in stroops (1 unit = 10,000,000 stroops) and all rates are scaled by 1e7 (100% APR = `10_000_000`).

#### `ndi_token`

| Parameter | Description | Mainnet value |
|---|---|---|
| `name` | Token name | `NdiPoint` |
| `symbol` | Token symbol | `NDI` |
| `decimals` | Decimal places | `7` |
| `admin` / owner | Initial owner, then multisig | `<MULTISIG_ADDRESS>` |
| `initial_supply` | Initial mint amount (stroops) | `<INITIAL_SUPPLY>` |

#### `ndi_lending`

| Parameter | Env var | Description | Mainnet value |
|---|---|---|---|
| `lending_asset` | `LENDING_ASSET_ID` | SEP-41 asset contract ID for the vault | `<MAINNET_ASSET_SAC>` |
| `deposit_cap` | `DEPOSIT_CAP` | Maximum total deposits (stroops) | `<MAINNET_CAP>` |
| `interest_rate` | `INTEREST_RATE` | Borrower APR, scaled by 1e7 | `<MAINNET_RATE>` |
| `owner` | — | Initial owner, then multisig | `<MULTISIG_ADDRESS>` |

#### `ndi_staking`

| Parameter | Env var | Description | Mainnet value |
|---|---|---|---|
| `lp_token` | `LP_TOKEN_ID` | SEP-41 LP token contract ID to stake | `<MAINNET_LP_SAC>` |
| `reward_rate` | `REWARD_RATE` | Staking APR, scaled by 1e7 | `<MAINNET_REWARD_RATE>` |
| `min_stake` | `MIN_STAKE` | Minimum stake (stroops) | `<MAINNET_MIN_STAKE>` |
| `max_stake` | `MAX_STAKE` | Maximum stake (stroops) | `<MAINNET_MAX_STAKE>` |
| `cooldown_seconds` | `COOLDOWN_SECONDS` | Unstake cooldown (seconds) | `<MAINNET_COOLDOWN>` |
| `owner` | — | Initial owner, then multisig | `<MULTISIG_ADDRESS>` |

### 5. Deploying

```bash
NETWORK=mainnet \
STELLAR_IDENTITY=ndi-mainnet-deployer \
LENDING_ASSET_ID=<MAINNET_ASSET_SAC> \
LP_TOKEN_ID=<MAINNET_LP_SAC> \
DEPOSIT_CAP=<MAINNET_CAP> \
INTEREST_RATE=<MAINNET_RATE> \
REWARD_RATE=<MAINNET_REWARD_RATE> \
MIN_STAKE=<MAINNET_MIN_STAKE> \
MAX_STAKE=<MAINNET_MAX_STAKE> \
COOLDOWN_SECONDS=<MAINNET_COOLDOWN> \
./stellar/scripts/deploy_testnet.sh
```

> Validate the mainnet configuration first with `--dry-run` (see [Dry-run / validate mode](#dry-run--validate-mode)) before executing the deployment. The script's `NETWORK` variable defaults to `testnet`; pass `NETWORK=mainnet` to target mainnet.

### 6. After deploying

- [ ] Record all contract IDs from the output JSON.
- [ ] Confirm the built WASM matches `stellar/deployments/wasm-digests.txt` (`sha256sum -c`) and commit the digest file with the deployment JSON.
- [ ] Confirm the on-chain WASM hash of each deployed contract matches the digest recorded for the release.
- [ ] Transfer ownership on all three contracts to the multisig (see [Admin transfer](#admin-transfer)) and verify `owner` on each.
- [ ] Fund the reward pool.
- [ ] Verify at least one deposit, borrow, and stake via the app before announcing.
- [ ] Publish the deployment JSON (without private keys) to the repository.

---

## Upgrading contracts

All three contracts implement the `Upgradeable` trait, which exposes:

```
upgrade(new_wasm_hash: BytesN<32>, operator: Address)
```

Only the contract owner can call `upgrade`. The upgrade replaces the contract's WASM bytecode atomically; storage is preserved.

### Upload new WASM

Build the updated contract and upload it to the network. `stellar contract upload` returns a 32-byte hash:

```bash
# Build
stellar contract build

# Upload (do not deploy)
NEW_HASH=$(stellar contract upload \
  --wasm stellar/target/wasm32v1-none/release/ndi_token.wasm \
  --source-account ndi-deployer \
  --network testnet)

echo "New WASM hash: $NEW_HASH"
```

### Apply the upgrade

```bash
stellar contract invoke \
  --id <CONTRACT_ID> \
  --source-account ndi-deployer \
  --network testnet \
  -- upgrade \
     --new_wasm_hash "$NEW_HASH" \
     --operator <OWNER_ADDRESS>
```

Replace `<CONTRACT_ID>` with the address of the contract you are upgrading (`ndi_token`, `ndi_lending`, or `ndi_staking`).

### Storage compatibility

Before upgrading, verify that the new WASM is compatible with the existing on-chain storage layout. Breaking changes to `#[contracttype]` data structures or `DataKey` variants corrupt stored state. See [docs/UPGRADEABILITY.md](../UPGRADEABILITY.md) for the full storage layout guide.

---

## Admin transfer

After deployment, ownership sits with the deployer identity. Transfer it to a multi-signature account before any mainnet traffic.

```bash
# Transfer ownership on NdiToken
stellar contract invoke \
  --id <NDI_TOKEN> \
  --source-account ndi-deployer \
  --network testnet \
  -- transfer_ownership \
     --new_owner <MULTISIG_ADDRESS>

# Transfer ownership on NdiLending
stellar contract invoke \
  --id <NDI_LENDING> \
  --source-account ndi-deployer \
  --network testnet \
  -- transfer_ownership \
     --new_owner <MULTISIG_ADDRESS>

# Transfer ownership on NdiStaking
stellar contract invoke \
  --id <NDI_STAKING> \
  --source-account ndi-deployer \
  --network testnet \
  -- transfer_ownership \
     --new_owner <MULTISIG_ADDRESS>
```

The `transfer_ownership` function is provided by the `stellar_access::ownable` library. After this call, only `<MULTISIG_ADDRESS>` can call owner-only functions (`mint`, `pause`, `upgrade`, `set_borrower`, `set_interest_rate`, `set_deposit_cap`, `emergency_withdraw`).

Verify the new owner:

```bash
stellar contract invoke --id <CONTRACT_ID> \
  --source-account ndi-deployer --network testnet \
  -- owner
```

---

## Pausing and emergency procedures

All three contracts support pause/unpause via the owner:

```bash
# Pause NdiStaking
stellar contract invoke --id <NDI_STAKING> \
  --source-account ndi-deployer --network testnet \
  -- pause --caller <OWNER_ADDRESS>

# Unpause NdiStaking
stellar contract invoke --id <NDI_STAKING> \
  --source-account ndi-deployer --network testnet \
  -- unpause --caller <OWNER_ADDRESS>
```

While paused:

- **NdiToken**: transfers, burns, minting, and reward distribution are blocked.
- **NdiLending**: deposits, withdrawals, and borrows are blocked. `emergency_withdraw` (owner-only, while paused) drains idle assets to a recovery address.
- **NdiStaking**: `stake`, `claim`, `request_unstake`, and `unstake` are blocked. `emergency_withdraw` (user-callable, always open) returns principal without rewards.

---

## Troubleshooting

**`error: the 'stellar' CLI is not installed`**
Install the Stellar CLI: `cargo install stellar-cli --locked`

**`error: missing ndi_token.wasm`**
The build step failed. Run `cd stellar && stellar contract build` manually and check the Rust compiler output.

**`error: LENDING_ASSET_ID must be a valid contract ID` / `error: LP_TOKEN_ID must be a valid contract ID`**
The override value is empty or malformed. Contract IDs start with `C` and are 56 characters long. Run `./stellar/scripts/deploy_testnet.sh --dry-run` to validate all overrides before deploying.

**Friendbot funding skipped**
The deployer account is already funded on testnet. This is expected on subsequent runs.

**`InsufficientLiquidity` when borrowing**
The lending vault has no deposited assets, or the borrower requested more than the idle balance. Deposit assets into the vault first.

**`InsufficientRewardPool` when claiming**
Fund the staking reward pool using `fund_rewards` before users stake.

**Contract invoke fails with `HostError: ContractError(1)`**
Error code 1 on NdiStaking is `InvalidAmount`; on NdiLending it is `InvalidAmount`; on NdiToken it is `InvalidAmount`. Check that the `--amount` argument is positive and in stroops (not in display units).

---

## Related documentation

- [Staking Guide](../Staking-Guide.md) — user-facing staking mechanics
- [Borrowing Guide](../Borrowing-Guide.md) — user-facing lending mechanics
- [NdiPoint Token Guide](../NdiPoint-Guide.md) — token roles and permit
- [Upgradeability Guide](../UPGRADEABILITY.md) — storage layout and upgrade safety
- [Local Stack](../LOCAL_STACK.md) — running the full stack locally with Docker
