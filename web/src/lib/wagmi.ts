import { connectorsForWallets } from "@rainbow-me/rainbowkit";
import {
  injectedWallet,
  metaMaskWallet,
  rabbyWallet,
  walletConnectWallet,
} from "@rainbow-me/rainbowkit/wallets";
import type { Chain } from "viem";
import { createConfig, http, type Transport } from "wagmi";
import { networks, walletConnectProjectId } from "./env";

const appName = "Payee Check";

// With a WalletConnect project id: extension wallets + QR for mobile wallets.
// Without one: any injected browser wallet (MetaMask, Rabby, …) still works.
const connectors = connectorsForWallets(
  walletConnectProjectId
    ? [
        { groupName: "Popular", wallets: [metaMaskWallet, rabbyWallet, walletConnectWallet] },
        { groupName: "More", wallets: [injectedWallet] },
      ]
    : [{ groupName: "Browser wallet", wallets: [injectedWallet] }],
  { appName, projectId: walletConnectProjectId ?? "not-set" },
);

const chains = networks.map((n) => n.chain) as [Chain, ...Chain[]];

export const wagmiConfig = createConfig({
  chains,
  connectors,
  transports: Object.fromEntries(chains.map((c) => [c.id, http()])) as Record<number, Transport>,
  ssr: true,
  // Aevum's multicall3 (0xcA11...) returns a NON-STANDARD aggregate3 shape:
  // just `Result[]`, without the canonical leading blockNumber word. viem
  // decodes that as (uint256, Result[]) and every batched read comes back
  // garbage (CHECK showed a false MISMATCH for a matching order, verified
  // 27 Nov via raw eth_call decode: the chain itself returns all-true).
  // Reads go direct (plain eth_call) instead. Slightly more RPC calls,
  // but every read is correct. Do NOT re-enable multicall on Aevum.
  batch: { multicall: false },
});
