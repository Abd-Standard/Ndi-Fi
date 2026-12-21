#!/usr/bin/env bash
# Builds and deploys NdiToken, NdiLending and NdiStaking to Stellar testnet,
# then writes the contract IDs to deployments/testnet.json.
#
# Usage (from anywhere):
#   ./stellar/scripts/deploy_testnet.sh
#
# Usage:
#   ./stellar/scripts/deploy_testnet.sh              # deploy to testnet
#   ./stellar/scripts/deploy_testnet.sh --dry-run    # validate inputs, print config
#   ./stellar/scripts/deploy_testnet.sh --validate   # alias for --dry-run
#
# Optional environment variables (all overrides; defaults shown):
#   STELLAR_IDENTITY   CLI identity name to deploy with      (default: ndi-deployer)
#                      Must be a non-empty string.
#   LENDING_ASSET_ID   SEP-41 asset for the lending vault    (default: native XLM SAC,
#                      resolved via `stellar contract id asset --asset native`).
#                      When set, must be a valid contract/asset ID (C... or
#                      <CODE>:<ISSUER>).
#   LP_TOKEN_ID        SEP-41 LP token to stake (e.g. a Soroswap pair).
#                      Default: a testnet-only placeholder asset "NDILP" issued by
#                      the deployer and wrapped in a Stellar Asset Contract.
#                      When set, must be a valid contract/asset ID (C... or
#                      <CODE>:<ISSUER>).
#   DEPOSIT_CAP        Lending deposit cap in stroops       (default: 100,000 units = 1000000000000)
#                      Must be a positive integer.
#   INTEREST_RATE      Borrower APR scaled by 1e7            (default: 500000 = 5%)
#                      Must be a non-negative integer.
#   REWARD_RATE        Staking APR scaled by 1e7             (default: 1000000 = 10%)
#                      Must be a non-negative integer.
#   MIN_STAKE          Minimum stake in stroops              (default: 1 unit = 10000000)
#                      Must be a non-negative integer.
#   MAX_STAKE          Maximum stake in stroops              (default: 1,000,000 units = 10000000000000)
#                      Must be a non-negative integer and >= MIN_STAKE.
#   COOLDOWN_SECONDS   Unstake cooldown                      (default: 1814400 = 21 days)
#                      Must be a non-negative integer.
#
# The script never prints or writes secret keys. Keys live in the Stellar CLI
# config directory (~/.config/stellar by default), which is outside this repo.
#
# Idempotency: if deployments/testnet.json already exists, any contract whose
# ID is recorded there is reused instead of redeployed. Only missing contracts
# are deployed, and the file is rewritten with the merged result.
#
# JSON schema of deployments/testnet.json (public data only):
#   {
#     "network": "testnet",                 # string, Stellar network name
#     "deployed_at": "2024-01-01T00:00:00Z",# string, UTC ISO-8601 timestamp of last write
#     "git_sha": "<40-char sha or unknown>",# string, `git rev-parse HEAD` at deploy time
#     "deployer": "G...",                   # string, deployer public key
#     "contracts": {                        # object, contract IDs (C...)
#       "ndi_token": "C...",
#       "ndi_lending": "C...",
#       "ndi_staking": "C..."
#     },
#     "assets": {                           # object, asset/contract IDs used
#       "lending_asset": "C... or <CODE>:<ISSUER>",
#       "lp_token": "C... or <CODE>:<ISSUER>"
#     },
#     "wasm_hashes": {                      # object, sha256 hex of each built .wasm
#       "ndi_token": "<64 hex chars>",
#       "ndi_lending": "<64 hex chars>",
#       "ndi_staking": "<64 hex chars>"
#     }
#   }
=======

set -euo pipefail

NETWORK="testnet"
UNIT=10000000
IDENTITY="${STELLAR_IDENTITY:-ndi-deployer}"
DEPOSIT_CAP="${DEPOSIT_CAP:-$((100000 * UNIT))}"
INTEREST_RATE="${INTEREST_RATE:-500000}"
REWARD_RATE="${REWARD_RATE:-1000000}"
MIN_STAKE="${MIN_STAKE:-${UNIT}}"
MAX_STAKE="${MAX_STAKE:-$((1000000 * UNIT))}"
COOLDOWN_SECONDS="${COOLDOWN_SECONDS:-1814400}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STELLAR_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
WASM_DIR="${STELLAR_DIR}/target/wasm32v1-none/release"
OUT_FILE="${STELLAR_DIR}/deployments/${NETWORK}.json"

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

DRY_RUN=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run|--validate)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      die "unknown argument '$1' (supported: --dry-run, --validate, --help)"
      ;;
  esac
done

is_uint() { [[ "$1" =~ ^[0-9]+$ ]]; }
is_asset_id() {
  # Accept a contract ID (C... 56 chars) or a classic asset "<CODE>:<ISSUER>".
  [[ "$1" =~ ^C[A-Z2-7]{55}$ ]] || [[ "$1" =~ ^[A-Za-z0-9]{1,12}:G[A-Z2-7]{55}$ ]]
}

validate_config() {
  local errors=0
  fail() { printf 'error: %s\n' "$*" >&2; errors=$((errors + 1)); }

  [[ -n "${IDENTITY}" ]] || fail "STELLAR_IDENTITY must not be empty"

  is_uint "${DEPOSIT_CAP}" || fail "DEPOSIT_CAP must be a non-negative integer (got '${DEPOSIT_CAP}')"
  if is_uint "${DEPOSIT_CAP}" && [[ "${DEPOSIT_CAP}" -le 0 ]]; then
    fail "DEPOSIT_CAP must be greater than zero (got '${DEPOSIT_CAP}')"
  fi
  is_uint "${INTEREST_RATE}" || fail "INTEREST_RATE must be a non-negative integer (got '${INTEREST_RATE}')"
  is_uint "${REWARD_RATE}" || fail "REWARD_RATE must be a non-negative integer (got '${REWARD_RATE}')"
  is_uint "${MIN_STAKE}" || fail "MIN_STAKE must be a non-negative integer (got '${MIN_STAKE}')"
  is_uint "${MAX_STAKE}" || fail "MAX_STAKE must be a non-negative integer (got '${MAX_STAKE}')"
  is_uint "${COOLDOWN_SECONDS}" || fail "COOLDOWN_SECONDS must be a non-negative integer (got '${COOLDOWN_SECONDS}')"

  if is_uint "${MIN_STAKE}" && is_uint "${MAX_STAKE}" && [[ "${MAX_STAKE}" -lt "${MIN_STAKE}" ]]; then
    fail "MAX_STAKE (${MAX_STAKE}) must be >= MIN_STAKE (${MIN_STAKE})"
  fi

  if [[ -n "${LENDING_ASSET_ID:-}" ]] && ! is_asset_id "${LENDING_ASSET_ID}"; then
    fail "LENDING_ASSET_ID must be a contract ID (C...) or '<CODE>:<ISSUER>' (got '${LENDING_ASSET_ID}')"
  fi
  if [[ -n "${LP_TOKEN_ID:-}" ]] && ! is_asset_id "${LP_TOKEN_ID}"; then
    fail "LP_TOKEN_ID must be a contract ID (C...) or '<CODE>:<ISSUER>' (got '${LP_TOKEN_ID}')"
  fi

  [[ "${errors}" -eq 0 ]] || die "configuration validation failed (${errors} problem(s)); see messages above"
}

validate_config

if [[ "${DRY_RUN}" -eq 1 ]]; then
  log "Dry-run mode: validating configuration only (no keys generated, no funding, no build, no transactions)"
  if [[ -n "${LENDING_ASSET_ID:-}" ]]; then
    LENDING_ASSET_DESC="${LENDING_ASSET_ID} (override)"
  else
    LENDING_ASSET_DESC="native XLM SAC (default)"
  fi
  if [[ -n "${LP_TOKEN_ID:-}" ]]; then
    LP_TOKEN_DESC="${LP_TOKEN_ID} (override)"
  else
    LP_TOKEN_DESC="placeholder NDILP SAC issued by ${IDENTITY} (default)"
  fi
  cat >&2 <<EOF
==> Resolved configuration:
    NETWORK            = ${NETWORK}
    STELLAR_IDENTITY   = ${IDENTITY}
    LENDING_ASSET_ID   = ${LENDING_ASSET_DESC}
    LP_TOKEN_ID        = ${LP_TOKEN_DESC}
    DEPOSIT_CAP        = ${DEPOSIT_CAP}
    INTEREST_RATE      = ${INTEREST_RATE}
    REWARD_RATE        = ${REWARD_RATE}
    MIN_STAKE          = ${MIN_STAKE}
    MAX_STAKE          = ${MAX_STAKE}
    COOLDOWN_SECONDS   = ${COOLDOWN_SECONDS}
    OUT_FILE           = ${OUT_FILE}
EOF
  log "Validation passed"
  exit 0
fi

command -v stellar >/dev/null 2>&1 || {
  echo "error: the 'stellar' CLI is not installed. See stellar/README.md." >&2
  exit 1
}

# 1. Identity: reuse if it exists, otherwise generate. Only the public key is shown.
if stellar keys public-key "${IDENTITY}" >/dev/null 2>&1; then
  log "Reusing identity '${IDENTITY}'"
else
  log "Generating identity '${IDENTITY}'"
  stellar keys generate "${IDENTITY}" >/dev/null
fi
DEPLOYER="$(stellar keys public-key "${IDENTITY}")"
log "Deployer: ${DEPLOYER}"

# 2. Fund through Friendbot (safe to repeat).
log "Funding deployer with Friendbot"
stellar keys fund "${IDENTITY}" --network "${NETWORK}" >/dev/null 2>&1 \
  || log "Friendbot funding skipped (account probably already funded)"

# 3. Build all contracts.
log "Building contracts"
(cd "${STELLAR_DIR}" && stellar contract build >/dev/null)
for wasm in ndi_token ndi_lending ndi_staking; do
  [[ -f "${WASM_DIR}/${wasm}.wasm" ]] || { echo "error: missing ${wasm}.wasm" >&2; exit 1; }
done

# Compute sha256 of each built WASM (portable across Linux/macOS).
wasm_sha256() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${file}" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${file}" | awk '{print $1}'
  else
    die "neither sha256sum nor shasum is available to hash ${file}"
  fi
}
WASM_HASH_TOKEN="$(wasm_sha256 "${WASM_DIR}/ndi_token.wasm")"
WASM_HASH_LENDING="$(wasm_sha256 "${WASM_DIR}/ndi_lending.wasm")"
WASM_HASH_STAKING="$(wasm_sha256 "${WASM_DIR}/ndi_staking.wasm")"

# Current git SHA (best effort; falls back to "unknown" outside a git checkout).
GIT_SHA="$(git -C "${STELLAR_DIR}" rev-parse HEAD 2>/dev/null || echo unknown)"

# Read a string field from the existing deployment JSON, if present.
# Usage: read_existing_field <top-level key>
read_existing_field() {
  local key="$1"
  [[ -f "${OUT_FILE}" ]] || return 0
  sed -n "s/^[[:space:]]*\"${key}\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "${OUT_FILE}" | head -n 1
}

# Read a contract ID from the existing deployment JSON's "contracts" object.
# Usage: read_existing_contract <contract name>
read_existing_contract() {
  local name="$1"
  [[ -f "${OUT_FILE}" ]] || return 0
  # Restrict to the "contracts" block so keys in other objects cannot match.
  awk -v name="${name}" '
    /"contracts"[[:space:]]*:[[:space:]]*\{/ { in_contracts = 1; next }
    in_contracts && /\}/ { in_contracts = 0 }
    in_contracts {
      pattern = "\"" name "\"[[:space:]]*:[[:space:]]*\"([^\"]*)\""
      if (match($0, pattern)) {
        line = substr($0, RSTART, RLENGTH)
        sub(/^[^:]*:[[:space:]]*"/, "", line)
        sub(/"$/, "", line)
        print line
        exit
      }
    }
  ' "${OUT_FILE}"
}

EXISTING_TOKEN="$(read_existing_contract ndi_token)"
EXISTING_LENDING="$(read_existing_contract ndi_lending)"
EXISTING_STAKING="$(read_existing_contract ndi_staking)"
if [[ -n "${EXISTING_TOKEN}${EXISTING_LENDING}${EXISTING_STAKING}" ]]; then
  log "Found existing deployment in ${OUT_FILE}; will skip already-deployed contracts"
fi
=======

deploy() {
  local wasm="$1"
  shift
  stellar contract deploy \
    --wasm "${WASM_DIR}/${wasm}.wasm" \
    --source-account "${IDENTITY}" \
    --network "${NETWORK}" \
    -- "$@"
}

# 4. Resolve the assets.
if [[ -n "${LENDING_ASSET_ID:-}" ]]; then
  LENDING_ASSET="${LENDING_ASSET_ID}"
else
  LENDING_ASSET="$(stellar contract id asset --asset native --network "${NETWORK}")"
fi
log "Lending asset: ${LENDING_ASSET}"

if [[ -n "${LP_TOKEN_ID:-}" ]]; then
  LP_TOKEN="${LP_TOKEN_ID}"
else
  LP_ASSET="NDILP:${DEPLOYER}"
  LP_TOKEN="$(stellar contract id asset --asset "${LP_ASSET}" --network "${NETWORK}")"
  log "Deploying placeholder LP token SAC for ${LP_ASSET} (testnet only)"
  stellar contract asset deploy --asset "${LP_ASSET}" \
    --source-account "${IDENTITY}" --network "${NETWORK}" >/dev/null 2>&1 \
    || log "Placeholder LP token SAC already deployed"
fi
log "LP token: ${LP_TOKEN}"

# 5. Deploy contracts with constructor arguments (skipping any already recorded).
if [[ -n "${EXISTING_TOKEN}" ]]; then
  NDI_TOKEN="${EXISTING_TOKEN}"
  log "NdiToken already deployed, skipping: ${NDI_TOKEN}"
else
  log "Deploying NdiToken"
  NDI_TOKEN="$(deploy ndi_token --owner "${DEPLOYER}")"
  log "NdiToken: ${NDI_TOKEN}"
fi

if [[ -n "${EXISTING_LENDING}" ]]; then
  NDI_LENDING="${EXISTING_LENDING}"
  log "NdiLending already deployed, skipping: ${NDI_LENDING}"
else
  log "Deploying NdiLending"
  NDI_LENDING="$(deploy ndi_lending \
    --owner "${DEPLOYER}" \
    --asset "${LENDING_ASSET}" \
    --name "Ndi Lending Share" \
    --symbol "nLEND" \
    --deposit_cap "${DEPOSIT_CAP}" \
    --interest_rate "${INTEREST_RATE}")"
  log "NdiLending: ${NDI_LENDING}"
fi

if [[ -n "${EXISTING_STAKING}" ]]; then
  NDI_STAKING="${EXISTING_STAKING}"
  log "NdiStaking already deployed, skipping: ${NDI_STAKING}"
else
  log "Deploying NdiStaking"
  NDI_STAKING="$(deploy ndi_staking \
    --owner "${DEPLOYER}" \
    --stake_token "${LP_TOKEN}" \
    --reward_token "${NDI_TOKEN}" \
    --reward_rate "${REWARD_RATE}" \
    --min_stake "${MIN_STAKE}" \
    --max_stake "${MAX_STAKE}" \
    --cooldown "${COOLDOWN_SECONDS}")"
  log "NdiStaking: ${NDI_STAKING}"
fi

# 5b. Query and log the deployed contract version() view.
contract_version() {
  local contract_id="$1"
  stellar contract invoke \
    --id "${contract_id}" \
    --source-account "${IDENTITY}" \
    --network "${NETWORK}" \
    -- version 2>/dev/null | tr -d '"'
}

for pair in "NdiToken:${NDI_TOKEN}" "NdiLending:${NDI_LENDING}" "NdiStaking:${NDI_STAKING}"; do
  name="${pair%%:*}"
  id="${pair#*:}"
  ver="$(contract_version "${id}" || true)"
  if [[ -n "${ver}" ]]; then
    log "${name} version: ${ver} (${id})"
  else
    log "${name} version: unavailable (${id})"
  fi
done

# 6. Record the deployment (public data only).
mkdir -p "$(dirname "${OUT_FILE}")"
TMP_FILE="${OUT_FILE}.tmp.$$"
cat >"${TMP_FILE}" <<EOF
{
  "network": "${NETWORK}",
  "deployed_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "git_sha": "${GIT_SHA}",
  "deployer": "${DEPLOYER}",
  "contracts": {
    "ndi_token": "${NDI_TOKEN}",
    "ndi_lending": "${NDI_LENDING}",
    "ndi_staking": "${NDI_STAKING}"
  },
  "assets": {
    "lending_asset": "${LENDING_ASSET}",
    "lp_token": "${LP_TOKEN}"
  },
  "wasm_hashes": {
    "ndi_token": "${WASM_HASH_TOKEN}",
    "ndi_lending": "${WASM_HASH_LENDING}",
    "ndi_staking": "${WASM_HASH_STAKING}"
  }
}
EOF
mv "${TMP_FILE}" "${OUT_FILE}"
log "Wrote ${OUT_FILE}"
log "Next: fund the staking reward pool, e.g."
log "  stellar contract invoke --id ${NDI_STAKING} --source-account ${IDENTITY} --network ${NETWORK} -- fund_rewards --from ${DEPLOYER} --amount <stroops>"
