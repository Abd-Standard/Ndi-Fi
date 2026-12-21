function normalizeChainId(value) {
  let chainId = value;
  if (typeof chainId === 'string') {
    if (/^0x[0-9a-f]+$/i.test(chainId)) {
      chainId = Number.parseInt(chainId.slice(2), 16);
    } else if (/^\d+$/.test(chainId)) {
      chainId = Number(chainId);
    }
  } else if (typeof chainId === 'bigint' && chainId <= BigInt(Number.MAX_SAFE_INTEGER)) {
    chainId = Number(chainId);
  }

  if (!Number.isSafeInteger(chainId) || chainId < 1) {
    throw new TypeError(`Invalid chain ID: ${String(value)}`);
  }
  return chainId;
}

/**
 * Minimal ABIs for the NdiFi protocol contracts. These cover the read/write
 * surface the dApp needs and are shared across all supported chains.
 */
export const CONTRACT_ABIS = Object.freeze({
  NdiFiVault: Object.freeze([
    {
      type: 'function',
      name: 'deposit',
      stateMutability: 'nonpayable',
      inputs: [
        { name: 'assets', type: 'uint256' },
        { name: 'receiver', type: 'address' },
      ],
      outputs: [{ name: 'shares', type: 'uint256' }],
    },
    {
      type: 'function',
      name: 'withdraw',
      stateMutability: 'nonpayable',
      inputs: [
        { name: 'assets', type: 'uint256' },
        { name: 'receiver', type: 'address' },
        { name: 'owner', type: 'address' },
      ],
      outputs: [{ name: 'shares', type: 'uint256' }],
    },
    {
      type: 'function',
      name: 'balanceOf',
      stateMutability: 'view',
      inputs: [{ name: 'account', type: 'address' }],
      outputs: [{ name: '', type: 'uint256' }],
    },
    {
      type: 'function',
      name: 'totalAssets',
      stateMutability: 'view',
      inputs: [],
      outputs: [{ name: '', type: 'uint256' }],
    },
  ]),
  NdiFiLending: Object.freeze([
    {
      type: 'function',
      name: 'supply',
      stateMutability: 'nonpayable',
      inputs: [
        { name: 'asset', type: 'address' },
        { name: 'amount', type: 'uint256' },
        { name: 'onBehalfOf', type: 'address' },
      ],
      outputs: [],
    },
    {
      type: 'function',
      name: 'borrow',
      stateMutability: 'nonpayable',
      inputs: [
        { name: 'asset', type: 'address' },
        { name: 'amount', type: 'uint256' },
        { name: 'onBehalfOf', type: 'address' },
      ],
      outputs: [],
    },
    {
      type: 'function',
      name: 'repay',
      stateMutability: 'nonpayable',
      inputs: [
        { name: 'asset', type: 'address' },
        { name: 'amount', type: 'uint256' },
        { name: 'onBehalfOf', type: 'address' },
      ],
      outputs: [],
    },
    {
      type: 'function',
      name: 'getUserAccountData',
      stateMutability: 'view',
      inputs: [{ name: 'user', type: 'address' }],
      outputs: [
        { name: 'totalCollateral', type: 'uint256' },
        { name: 'totalDebt', type: 'uint256' },
        { name: 'healthFactor', type: 'uint256' },
      ],
    },
  ]),
  NdiFiStaking: Object.freeze([
    {
      type: 'function',
      name: 'stake',
      stateMutability: 'nonpayable',
      inputs: [{ name: 'amount', type: 'uint256' }],
      outputs: [],
    },
    {
      type: 'function',
      name: 'unstake',
      stateMutability: 'nonpayable',
      inputs: [{ name: 'amount', type: 'uint256' }],
      outputs: [],
    },
    {
      type: 'function',
      name: 'claimRewards',
      stateMutability: 'nonpayable',
      inputs: [],
      outputs: [{ name: 'reward', type: 'uint256' }],
    },
    {
      type: 'function',
      name: 'stakedBalance',
      stateMutability: 'view',
      inputs: [{ name: 'account', type: 'address' }],
      outputs: [{ name: '', type: 'uint256' }],
    },
  ]),
  NdiPoint: Object.freeze([
    {
      type: 'function',
      name: 'balanceOf',
      stateMutability: 'view',
      inputs: [{ name: 'account', type: 'address' }],
      outputs: [{ name: '', type: 'uint256' }],
    },
    {
      type: 'function',
      name: 'totalSupply',
      stateMutability: 'view',
      inputs: [],
      outputs: [{ name: '', type: 'uint256' }],
    },
    {
      type: 'function',
      name: 'transfer',
      stateMutability: 'nonpayable',
      inputs: [
        { name: 'to', type: 'address' },
        { name: 'amount', type: 'uint256' },
      ],
      outputs: [{ name: '', type: 'bool' }],
    },
  ]),
});

export const CONTRACT_NAMES = Object.freeze(Object.keys(CONTRACT_ABIS));

/**
 * Schema for `stellar/deployments/testnet.json`, written by
 * `stellar/deploy_testnet.sh`:
 *
 * {
 *   "network": "testnet",                       // string, required
 *   "gitSha": "<40-char hex commit sha>",       // string, required
 *   "deployedAt": "2024-01-01T00:00:00.000Z",   // ISO-8601 string, required
 *   "contracts": {                              // object, required
 *     "<ContractName>": {                       // e.g. "NdiFiVault"
 *       "contractId": "C...",                   // Soroban contract ID, required
 *       "wasmHash": "<64-char hex>",            // required
 *       "wasmPath": "target/...",               // optional
 *       "deployedAt": "2024-01-01T00:00:00Z"    // optional ISO-8601
 *     }
 *   }
 * }
 */
export const STELLAR_DEPLOYMENT_PATH = 'stellar/deployments/testnet.json';

const STELLAR_CONTRACT_ID_PATTERN = /^C[A-Z2-7]{55}$/;
const HEX_SHA_PATTERN = /^[0-9a-f]{40}$/i;
const HEX_WASM_HASH_PATTERN = /^[0-9a-f]{64}$/i;

function assertNonEmptyString(value, field) {
  if (typeof value !== 'string' || value.trim() === '') {
    throw new TypeError(`Invalid Stellar deployment: "${field}" must be a non-empty string.`);
  }
  return value;
}

function assertIsoTimestamp(value, field) {
  assertNonEmptyString(value, field);
  if (Number.isNaN(Date.parse(value))) {
    throw new TypeError(`Invalid Stellar deployment: "${field}" must be an ISO-8601 timestamp.`);
  }
  return value;
}

/**
 * Validate a parsed `stellar/deployments/testnet.json` document and return a
 * frozen, normalized copy. Throws a descriptive error for missing or malformed
 * fields.
 */
export function parseStellarDeployment(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new TypeError('Invalid Stellar deployment: expected a JSON object.');
  }

  const network = assertNonEmptyString(raw.network, 'network');
  const gitSha = assertNonEmptyString(raw.gitSha, 'gitSha');
  if (!HEX_SHA_PATTERN.test(gitSha)) {
    throw new TypeError(
      `Invalid Stellar deployment: "gitSha" must be a 40-character hex commit SHA, got "${gitSha}".`,
    );
  }
  const deployedAt = assertIsoTimestamp(raw.deployedAt, 'deployedAt');

  if (!raw.contracts || typeof raw.contracts !== 'object' || Array.isArray(raw.contracts)) {
    throw new TypeError('Invalid Stellar deployment: "contracts" must be an object.');
  }

  const contractNames = Object.keys(raw.contracts);
  if (contractNames.length === 0) {
    throw new TypeError('Invalid Stellar deployment: "contracts" must not be empty.');
  }

  const contracts = {};
  for (const name of contractNames) {
    const entry = raw.contracts[name];
    const prefix = `contracts.${name}`;
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      throw new TypeError(`Invalid Stellar deployment: "${prefix}" must be an object.`);
    }
    const contractId = assertNonEmptyString(entry.contractId, `${prefix}.contractId`);
    if (!STELLAR_CONTRACT_ID_PATTERN.test(contractId)) {
      throw new TypeError(
        `Invalid Stellar deployment: "${prefix}.contractId" must be a Soroban contract ID (C...), got "${contractId}".`,
      );
    }
    const wasmHash = assertNonEmptyString(entry.wasmHash, `${prefix}.wasmHash`);
    if (!HEX_WASM_HASH_PATTERN.test(wasmHash)) {
      throw new TypeError(
        `Invalid Stellar deployment: "${prefix}.wasmHash" must be a 64-character hex string, got "${wasmHash}".`,
      );
    }
    const normalized = { contractId, wasmHash };
    if (entry.wasmPath !== undefined) {
      normalized.wasmPath = assertNonEmptyString(entry.wasmPath, `${prefix}.wasmPath`);
    }
    if (entry.deployedAt !== undefined) {
      normalized.deployedAt = assertIsoTimestamp(entry.deployedAt, `${prefix}.deployedAt`);
    }
    contracts[name] = Object.freeze(normalized);
  }

  return Object.freeze({
    network,
    gitSha,
    deployedAt,
    contracts: Object.freeze(contracts),
  });
}

/**
 * Load and validate the Stellar testnet deployment manifest.
 *
 * @param {object} [options]
 * @param {string} [options.url] Base URL or full path to the manifest.
 * @param {typeof fetch} [options.fetchImpl] Injected fetch implementation.
 * @param {() => Promise<unknown>} [options.load] Injected loader returning the
 *   parsed JSON document (useful for tests or bundlers).
 * @returns {Promise<ReturnType<typeof parseStellarDeployment>>}
 */
export async function loadStellarDeployment(options = {}) {
  const { url = STELLAR_DEPLOYMENT_PATH, fetchImpl, load } = options;

  let raw;
  if (typeof load === 'function') {
    raw = await load();
  } else {
    const doFetch = fetchImpl ?? (typeof fetch === 'function' ? fetch : undefined);
    if (!doFetch) {
      throw new Error('No fetch implementation available to load the Stellar deployment manifest.');
    }
    const response = await doFetch(url);
    if (!response || !response.ok) {
      const status = response ? `${response.status} ${response.statusText ?? ''}`.trim() : 'no response';
      throw new Error(`Failed to load Stellar deployment manifest from "${url}" (${status}).`);
    }
    raw = await response.json();
  }

  return parseStellarDeployment(raw);
}

/**
 * Build a lookup over a validated Stellar deployment manifest, mirroring the
 * shape of the EVM registry helpers.
 */
export function createStellarContractRegistry(deployment) {
  const manifest = parseStellarDeployment(deployment);
  const names = Object.freeze(Object.keys(manifest.contracts));

  function getContractEntry(contractName) {
    const entry = manifest.contracts[contractName];
    if (!entry) {
      throw new Error(
        `Unknown Stellar contract "${contractName}". Known contracts: ${names.join(', ')}.`,
      );
    }
    return entry;
  }

  return Object.freeze({
    network: manifest.network,
    gitSha: manifest.gitSha,
    deployedAt: manifest.deployedAt,
    contractNames: names,
    getContractEntry,
    getContractId: (contractName) => getContractEntry(contractName).contractId,
    getWasmHash: (contractName) => getContractEntry(contractName).wasmHash,
    getContracts: () => manifest.contracts,
  });
}

/**
 * Create lookups for the configured networks and their deployed contracts.
 * The wallet's connected chain is authoritative; there is no silent fallback.
 */
export function createContractRegistry(config) {
  if (!config?.networks || typeof config.networks !== 'object') {
    throw new TypeError('A valid client configuration is required');
  }

  const networks = new Map(
    Object.values(config.networks).map((network) => [normalizeChainId(network.chainId), network]),
  );
  const supportedChainIds = [...networks.keys()].sort((a, b) => a - b);

  function getNetworkConfig(chainId) {
    const id = normalizeChainId(chainId);
    const network = networks.get(id);
    if (!network) {
      throw new Error(
        `Unsupported chain ID ${id}. Supported chain IDs: ${supportedChainIds.join(', ')}.`,
      );
    }
    return network;
  }

  function getContractAddress(chainId, contractName) {
    const network = getNetworkConfig(chainId);
    const address = network.addresses?.[contractName];
    if (!address) {
      throw new Error(`Unknown contract "${contractName}" for chain ID ${network.chainId}.`);
    }
    return address;
  }

  function getContractAbi(contractName) {
    const abi = CONTRACT_ABIS[contractName];
    if (!abi) {
      throw new Error(
        `Unknown contract "${contractName}". Known contracts: ${CONTRACT_NAMES.join(', ')}.`,
      );
    }
    return abi;
  }

  /**
   * Build viem-compatible contract objects (address + abi) for every known
   * contract deployed on the given chain ID.
   */
  function getContracts(chainId) {
    const network = getNetworkConfig(chainId);
    const contracts = {};
    for (const name of CONTRACT_NAMES) {
      const address = network.addresses?.[name];
      if (!address) {
        throw new Error(`Unknown contract "${name}" for chain ID ${network.chainId}.`);
      }
      contracts[name] = Object.freeze({ address, abi: CONTRACT_ABIS[name] });
    }
    return Object.freeze(contracts);
  }

  function getContract(chainId, contractName) {
    const network = getNetworkConfig(chainId);
    const address = getContractAddress(network.chainId, contractName);
    return Object.freeze({ address, abi: getContractAbi(contractName) });
  }

  async function getConnectedChainAddresses(provider) {
    if (!provider || typeof provider.request !== 'function') {
      throw new TypeError('A wallet provider with an EIP-1193 request method is required');
    }
    const chainId = await provider.request({ method: 'eth_chainId' });
    const network = getNetworkConfig(chainId);
    return Object.freeze({
      chainId: network.chainId,
      rpcUrl: network.rpcUrl,
      addresses: network.addresses,
    });
  }

  return Object.freeze({
    supportedChainIds: Object.freeze(supportedChainIds),
    getNetworkConfig,
    getContractAddress,
    getContractAbi,
    getContract,
    getContracts,
    getConnectedChainAddresses,
  });
}

export { normalizeChainId };
