// Agent Registry (CIS-8004) flows: build an Agent Card, register the agent, add the
// Concordium Badge (second pass, needs the token id), set the payment wallet.
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { CARDS_DIR, DATA_DIR, REPO_DIR } from './config.js';
import { mcp, type BuildPayload } from './mcp.js';
import { submitBuild, type LoadedAccount } from './chain.js';

export interface AgentSpec {
  /** File name of the hosted card, e.g. "guardian-agent.json". */
  file: string;
  name: string;
  description: string;
  skills: { id: string; name: string; description: string; tags: string[] }[];
}

export interface AgentState {
  file: string;
  tokenId?: string;
  badge?: string;
  owner?: string;
  agentWallet?: string;
  cardSha256?: string;
  txs: Record<string, string>;
}

const STATE_FILE = path.join(DATA_DIR, 'state.json');

export function loadState(): Record<string, AgentState> {
  return existsSync(STATE_FILE) ? JSON.parse(readFileSync(STATE_FILE, 'utf8')) : {};
}

export function saveState(state: Record<string, AgentState>) {
  mkdirSync(DATA_DIR, { recursive: true });
  writeFileSync(STATE_FILE, JSON.stringify(state, null, 2) + '\n');
}

export const sha256Hex = (bytes: Uint8Array | string) => createHash('sha256').update(bytes).digest('hex');

/** Writes the card exactly as it will be served and returns its hash. */
export function writeCard(file: string, cardJson: string): string {
  mkdirSync(CARDS_DIR, { recursive: true });
  writeFileSync(path.join(CARDS_DIR, file), cardJson);
  return sha256Hex(cardJson);
}

export const cardUrl = (base: string, file: string) => `${base.replace(/\/$/, '')}/${file}`;

/** Publishes the cards: commits docs/agents and pushes, so GitHub Pages serves the new bytes. */
export function publishCards(message: string) {
  const git = (...args: string[]) => execFileSync('git', args, { cwd: REPO_DIR, stdio: 'pipe' }).toString();
  git('add', 'docs/agents');
  if (!git('status', '--porcelain', 'docs/agents').trim()) return;
  git('commit', '-m', message);
  git('push', 'origin', 'HEAD');
}

/** Pass 1: a card without the badge (the badge needs the token id, which minting gives us). */
export async function buildCard(spec: AgentSpec, owner: string, agentUri: string, agentWallet?: string, tokenId?: string) {
  const out: any = await mcp('build_agent_card', {
    name: spec.name,
    description: spec.description,
    agent_uri: agentUri,
    owner_account: owner,
    agent_wallet: agentWallet ?? null,
    token_id: tokenId ?? null,
    version: '1.0.0',
    skills: spec.skills,
    provider: { organization: 'IBITI Labs', url: 'https://vovan1980.github.io/IBITILabs/' },
    documentation_url: 'https://github.com/VOVAN1980/ibiti-guardian',
  });
  return cardText(out);
}

/** The MCP tools return the card as a JSON string; we serve exactly those bytes. */
function cardText(out: any): string {
  const card = out.agent_card_json ?? out.card_json ?? out.card ?? out.agent_card ?? out;
  return typeof card === 'string' ? card : JSON.stringify(card, null, 2);
}

export async function register(owner: LoadedAccount, agentUri: string, hashHex: string) {
  const build = await mcp<BuildPayload>('build_register', {
    sender: owner.address.address,
    agent_uri: agentUri,
    metadata_hash_hex: hashHex,
  });
  return submitBuild(build, owner);
}

/** Finds the token id of the agent this owner registered at agentUri. */
export async function findTokenId(owner: string, agentUri: string): Promise<string | undefined> {
  const res: any = await mcp('agents_by_owner', { owner_account: owner });
  const agents: any[] = res.agents ?? res.items ?? res ?? [];
  const hit = agents.filter((a) => (a.agent_uri ?? a.agentUri) === agentUri).sort((a, b) => Number(b.token_id) - Number(a.token_id))[0];
  return hit ? String(hit.token_id ?? hit.tokenId) : undefined;
}

/** Pass 2: add the Concordium Badge to the served card. */
export async function addBadge(cardJson: string, owner: string, tokenId: string, agentWallet?: string) {
  const out: any = await mcp('build_agent_badge', {
    card_json: cardJson,
    owner_account: owner,
    token_id: tokenId,
    agent_wallet: agentWallet ?? null,
  });
  return cardText(out);
}

export async function setAgentUri(owner: LoadedAccount, tokenId: string, agentUri: string, hashHex: string) {
  const build = await mcp<BuildPayload>('build_set_agent_uri', {
    token_id: tokenId,
    agent_uri: agentUri,
    metadata_hash_hex: hashHex,
    sender: owner.address.address,
  });
  return submitBuild(build, owner);
}

/** Routes payments for the agent to `wallet`; the wallet's own key signs the canonical message. */
export async function setAgentWallet(owner: LoadedAccount, wallet: LoadedAccount, tokenId: string) {
  const deadline = Date.now() + 30 * 60 * 1000;
  const canon: any = await mcp('set_agent_wallet_canonical_bytes', {
    token_id: tokenId,
    new_wallet: wallet.address.address,
    deadline_unix_ms: deadline,
  });
  const messageHex: string = canon.message_hex ?? canon.bytes_hex ?? canon.canonical_bytes_hex ?? canon;
  const { ed25519 } = await import('./ed25519.js');
  const signature = await ed25519.sign(Buffer.from(messageHex, 'hex'), wallet.signKeyHex);
  const build = await mcp<BuildPayload>('build_set_agent_wallet', {
    token_id: tokenId,
    new_wallet: wallet.address.address,
    deadline_unix_ms: deadline,
    signature_hex: signature,
    sender: owner.address.address,
  });
  return submitBuild(build, owner);
}

export async function checkBadge(badge: string) {
  return mcp('check_badge', { id: badge });
}

export async function tokenAddress(tokenId: string): Promise<string> {
  const out: any = await mcp('token_address', { contract_index: 12802, contract_subindex: 0, token_id: tokenId });
  return out.token_address ?? out.address ?? out;
}
