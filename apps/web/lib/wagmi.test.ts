import { describe, it, expect } from 'vitest';
import { createPublicClient, http } from 'viem';
import { foundry } from 'viem/chains';

const ANVIL_RPC_URL = process.env.ANVIL_RPC_URL ?? 'http://127.0.0.1:8545';

describe('anvil smoke test', () => {
  it('connects to a local anvil node and reads chain id + block number', async () => {
    const client = createPublicClient({
      chain: foundry,
      transport: http(ANVIL_RPC_URL),
    });

    const chainId = await client.getChainId();
    expect(chainId).toBe(foundry.id);

    const blockNumber = await client.getBlockNumber();
    expect(typeof blockNumber).toBe('bigint');
    expect(blockNumber).toBeGreaterThanOrEqual(0n);
  });
});