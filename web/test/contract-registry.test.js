import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import {
  createContractRegistry,
  loadDeploymentFile,
  parseDeployment,
  readDeploymentFile,
} from '../config/contract-registry.js';
import { loadClientConfig } from '../config/client-config.js';

const MAINNET_POINT = '0x1111111111111111111111111111111111111111';
const TESTNET_POINT = '0x2222222222222222222222222222222222222222';

function createRegistry() {
  const config = loadClientConfig({
    NEXT_PUBLIC_MAINNET_CHAIN_ID: '1',
    NEXT_PUBLIC_MAINNET_RPC_URL: 'https://mainnet.example/rpc',
    NEXT_PUBLIC_MAINNET_NDI_POINT_ADDRESS: MAINNET_POINT,
    NEXT_PUBLIC_MAINNET_NDI_FI_VAULT_ADDRESS: '0x1111111111111111111111111111111111111112',
    NEXT_PUBLIC_MAINNET_NDI_FI_LENDING_ADDRESS: '0x1111111111111111111111111111111111111113',
    NEXT_PUBLIC_MAINNET_NDI_STAKING_ADDRESS: '0x1111111111111111111111111111111111111114',
    NEXT_PUBLIC_TESTNET_CHAIN_ID: '11155111',
    NEXT_PUBLIC_TESTNET_RPC_URL: 'https://testnet.example/rpc',
    NEXT_PUBLIC_TESTNET_NDI_POINT_ADDRESS: TESTNET_POINT,
    NEXT_PUBLIC_TESTNET_NDI_FI_VAULT_ADDRESS: '0x2222222222222222222222222222222222222222',
    NEXT_PUBLIC_TESTNET_NDI_FI_LENDING_ADDRESS: '0x2222222222222222222222222222222222222223',
    NEXT_PUBLIC_TESTNET_NDI_STAKING_ADDRESS: '0x2222222222222222222222222222222222222224',
  });
  return createContractRegistry(config);
}

test('resolves mainnet and testnet addresses by chain ID and contract name', () => {
  const registry = createRegistry();

  assert.deepEqual(registry.supportedChainIds, [1, 11155111]);
  assert.equal(registry.getContractAddress(1, 'ndiPoint'), MAINNET_POINT);
  assert.equal(registry.getContractAddress('11155111', 'ndiPoint'), TESTNET_POINT);
});

test('selects the address registry from the connected wallet chain', async () => {
  const registry = createRegistry();
  const provider = {
    request: async ({ method }) => {
      assert.equal(method, 'eth_chainId');
      return '0xaa36a7';
    },
  };

  const connected = await registry.getConnectedChainAddresses(provider);
  assert.equal(connected.chainId, 11155111);
  assert.equal(connected.rpcUrl, 'https://testnet.example/rpc');
  assert.equal(connected.addresses.ndiPoint, TESTNET_POINT);
});

test('throws clear errors for unsupported chains, unknown contracts, and invalid providers', async () => {
  const registry = createRegistry();

  assert.throws(
    () => registry.getContractAddress(5, 'ndiPoint'),
    /Unsupported chain ID 5\. Supported chain IDs: 1, 11155111\./,
  );
  assert.throws(
    () => registry.getContractAddress(1, 'unknownContract'),
    /Unknown contract "unknownContract" for chain ID 1/,
  );
  await assert.rejects(
    () => registry.getConnectedChainAddresses({ request: async () => '0x5' }),
    /Unsupported chain ID 5/,
  );
  await assert.rejects(
    () => registry.getConnectedChainAddresses({}),
    /A wallet provider with an EIP-1193 request method is required/,
  );
});

function validDeployment() {
  return {
    network: 'testnet',
    chain_id: 11155111,
    git_sha: 'a'.repeat(40),
    contracts: {
      ndi_point: TESTNET_POINT,
      ndi_fi_vault: '0x2222222222222222222222222222222222222223',
      ndi_fi_lending: '0x2222222222222222222222222222222222222224',
      ndi_staking: '0x2222222222222222222222222222222222222225',
    },
    assets: {
      ndi: '0x2222222222222222222222222222222222222226',
    },
    wasm_hashes: {
      ndi_point: 'b'.repeat(64),
      ndi_fi_vault: 'c'.repeat(64),
    },
  };
}

test('parses a valid testnet deployment file', () => {
  const deployment = parseDeployment(validDeployment());

  assert.equal(deployment.network, 'testnet');
  assert.equal(deployment.chainId, 11155111);
  assert.equal(deployment.gitSha, 'a'.repeat(40));
  assert.equal(deployment.contracts.ndiPoint, TESTNET_POINT);
  assert.equal(deployment.contracts.ndiFiVault, '0x2222222222222222222222222222222222222223');
  assert.equal(deployment.assets.ndi, '0x2222222222222222222222222222222222222226');
  assert.equal(deployment.wasmHashes.ndiPoint, 'b'.repeat(64));
});

test('loads a deployment file from disk and exposes its addresses', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'deployments-'));
  try {
    const file = join(dir, 'testnet.json');
    await writeFile(file, JSON.stringify(validDeployment()), 'utf8');

    const deployment = await readDeploymentFile(file);
    assert.equal(deployment.chainId, 11155111);
    assert.equal(deployment.contracts.ndiPoint, TESTNET_POINT);

    const registry = createContractRegistry(
      loadClientConfig({
        NEXT_PUBLIC_MAINNET_CHAIN_ID: '1',
        NEXT_PUBLIC_MAINNET_RPC_URL: 'https://mainnet.example/rpc',
        NEXT_PUBLIC_MAINNET_NDI_POINT_ADDRESS: MAINNET_POINT,
        NEXT_PUBLIC_TESTNET_CHAIN_ID: '11155111',
        NEXT_PUBLIC_TESTNET_RPC_URL: 'https://testnet.example/rpc',
      }),
      { deployments: { testnet: deployment } },
    );
    assert.equal(registry.getContractAddress(11155111, 'ndiPoint'), TESTNET_POINT);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('loadDeploymentFile resolves the default stellar/deployments/testnet.json path', async () => {
  const deployment = await loadDeploymentFile({ network: 'testnet', readFile: async (path) => {
    assert.match(path, /stellar[\\/]deployments[\\/]testnet\.json$/);
    return JSON.stringify(validDeployment());
  } });

  assert.equal(deployment.contracts.ndiPoint, TESTNET_POINT);
});

test('rejects deployment files missing required schema fields', () => {
  const missingContracts = validDeployment();
  delete missingContracts.contracts;
  assert.throws(() => parseDeployment(missingContracts), /contracts/);

  const missingAssets = validDeployment();
  delete missingAssets.assets;
  assert.throws(() => parseDeployment(missingAssets), /assets/);

  const missingHashes = validDeployment();
  delete missingHashes.wasm_hashes;
  assert.throws(() => parseDeployment(missingHashes), /wasm_hashes/);

  const missingSha = validDeployment();
  delete missingSha.git_sha;
  assert.throws(() => parseDeployment(missingSha), /git_sha/);

  const badSha = validDeployment();
  badSha.git_sha = 'not-a-sha';
  assert.throws(() => parseDeployment(badSha), /git_sha/);

  const badAddress = validDeployment();
  badAddress.contracts.ndi_point = '0x1234';
  assert.throws(() => parseDeployment(badAddress), /ndi_point/);

  const badHash = validDeployment();
  badHash.wasm_hashes.ndi_point = 'zz';
  assert.throws(() => parseDeployment(badHash), /wasm_hashes\.ndi_point/);
});

test('reports clear errors for malformed or missing deployment files', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'deployments-'));
  try {
    const malformed = join(dir, 'malformed.json');
    await writeFile(malformed, '{ not json', 'utf8');
    await assert.rejects(() => readDeploymentFile(malformed), /malformed\.json/);

    const missing = join(dir, 'missing.json');
    await assert.rejects(() => readDeploymentFile(missing), /missing\.json/);

    await assert.rejects(
      () => loadDeploymentFile({ network: 'testnet', readFile: async () => { throw new Error('ENOENT'); } }),
      /testnet\.json/,
    );
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
