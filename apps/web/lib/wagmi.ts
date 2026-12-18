'use client';

import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { ReactNode, useState } from 'react';
import { WagmiProvider, createConfig, http } from 'wagmi';
import { mainnet, sepolia, hardhat } from 'wagmi/chains';
import { createPublicClient } from 'viem';

/**
 * Supported chains for the NdiFi dApp:
 * - mainnet: Ethereum mainnet (production)
 * - sepolia: Sepolia testnet (staging)
 * - hardhat: local anvil/hardhat node (development, chainId 31337)
 */
export const supportedChains = [mainnet, sepolia, hardhat] as const;

export type SupportedChain = (typeof supportedChains)[number];

/**
 * RPC URLs per chain. Override via environment variables where available.
 */
export const rpcUrls = {
  [mainnet.id]: process.env.NEXT_PUBLIC_MAINNET_RPC_URL ?? 'https://eth.llamarpc.com',
  [sepolia.id]: process.env.NEXT_PUBLIC_SEPOLIA_RPC_URL ?? 'https://rpc.sepolia.org',
  [hardhat.id]: process.env.NEXT_PUBLIC_ANVIL_RPC_URL ?? 'http://127.0.0.1:8545',
} as const;

/**
 * Wagmi config with viem transports for each supported chain.
 */
export const wagmiConfig = createConfig({
  chains: supportedChains,
  transports: {
    [mainnet.id]: http(rpcUrls[mainnet.id]),
    [sepolia.id]: http(rpcUrls[sepolia.id]),
    [hardhat.id]: http(rpcUrls[hardhat.id]),
  },
  ssr: true,
});

/**
 * Standalone viem public client for read-only interactions outside of React
 * (e.g. server-side data fetching, smoke tests).
 */
export const publicClient = createPublicClient({
  chain: hardhat,
  transport: http(rpcUrls[hardhat.id]),
});

/**
 * Create a fresh QueryClient. Exported so tests and server code can reuse it.
 */
export function createQueryClient() {
  return new QueryClient({
    defaultOptions: {
      queries: {
        staleTime: 30_000,
        refetchOnWindowFocus: false,
        retry: 1,
      },
    },
  });
}

export interface ProvidersProps {
  children: ReactNode;
  /** Optional pre-built query client (useful for tests). */
  queryClient?: QueryClient;
}

/**
 * App-wide provider wrapper combining WagmiProvider and React Query.
 * Use in app/layout.tsx:
 *
 *   <Providers>{children}</Providers>
 */
export function Providers({ children, queryClient }: ProvidersProps) {
  const [client] = useState(() => queryClient ?? createQueryClient());

  return (
    <WagmiProvider config={wagmiConfig}>
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    </WagmiProvider>
  );
}

export default Providers;