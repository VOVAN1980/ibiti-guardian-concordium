// Network constants and local paths for the Guardian <-> Concordium bridge.
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));

export const NETWORK = 'testnet' as const;
/** CAIP-2 id of Concordium testnet. */
export const CAIP2 = 'ccd:4221332d34e1694168c2a0c0b3fd0f27';

export const GRPC_HOST = 'grpc.testnet.concordium.com';
export const GRPC_PORT = 20000;

export const MCP_URL = 'https://agent-registry-mcp.concordium.com/mcp';
export const REGISTRY_REST = 'https://agent-registry-mcp.concordium.com';
export const WALLET_PROXY = 'https://wallet-proxy.testnet.concordium.com';

/** CIS-8004 Agent Registry and CIS-8 External Key Registry on testnet. */
export const AGENT_REGISTRY = { index: 12802n, subindex: 0n };
export const KEY_REGISTRY = { index: 12801n, subindex: 0n };

export const EXPLORER = 'https://ccdexplorer.io/testnet';

/** Account key exports (Browser Wallet "Export private key"). Never committed. */
export const KEYS_DIR = path.resolve(here, '..', '..', 'concordium-keys');
/** Local state: badges, audit log, owner proof (not committed). */
export const DATA_DIR = path.resolve(here, '..', 'data');
/** Agent cards, served byte for byte by GitHub Pages from /docs. */
export const CARDS_DIR = path.resolve(here, '..', '..', 'docs', 'agents');
/** Public base URL of the cards. */
export const CARD_BASE_URL = process.env.CARD_BASE_URL ?? 'https://vovan1980.github.io/ibiti-guardian-concordium/agents';
/** Root of this repository (cards are published by committing and pushing docs/). */
export const REPO_DIR = path.resolve(here, '..', '..');

export const explorerTx = (hash: string) => `${EXPLORER}/transaction/${hash}`;
export const explorerAccount = (address: string) => `${EXPLORER}/account/${address}`;
