// Registers the two agents on the Concordium testnet Agent Registry:
//   - "IBITI Guardian Agent": the wallet's AI assistant (owner: the human owner, pays from the agent wallet)
//   - "IBITI Risk Oracle": a second agent that sells risk readings over x402 (owner and wallet: the oracle account)
// Cards are written to docs/agents/, pushed, and served by GitHub Pages byte for byte.
// Run: npx tsx scripts/register-agents.ts [guardian|oracle]
import { loadAccount, type LoadedAccount } from '../src/chain.js';
import { CARD_BASE_URL, explorerTx } from '../src/config.js';
import {
  addBadge, buildCard, cardUrl, checkBadge, findTokenId, loadState, publishCards, register, saveState,
  setAgentUri, setAgentWallet, sha256Hex, tokenAddress, writeCard, type AgentSpec,
} from '../src/registry.js';

const base = CARD_BASE_URL;

const GUARDIAN: AgentSpec = {
  file: 'guardian-agent.json',
  name: 'IBITI Guardian Agent',
  description:
    'The AI assistant of the IBITI Guardian wallet. It prepares wallet actions and pays other agents only inside ' +
    "the owner's policy: per-payment and daily limits, allowed actions, PIN and the chosen mode (Advisor, Manual, " +
    'Autonomous). Before it pays another agent it checks that agent\'s Concordium badge; every step is written to an ' +
    'audit log whose hash is anchored on Concordium.',
  skills: [
    { id: 'policy-bounded-payments', name: 'Policy-bounded agent payments', description: 'Pays other agents over x402 only within the owner\'s limits and mode.', tags: ['x402', 'payments', 'policy'] },
    { id: 'counterparty-badge-check', name: 'Counterparty badge check', description: 'Checks a Concordium badge (registry, status, card hash, owner) before dealing with an agent.', tags: ['trust', 'cis-8004'] },
    { id: 'wallet-assistant', name: 'Wallet assistant', description: 'Explains and prepares wallet actions by voice or text; the owner confirms.', tags: ['wallet', 'voice', 'assistant'] },
  ],
};

const ORACLE: AgentSpec = {
  file: 'risk-oracle.json',
  name: 'IBITI Risk Oracle',
  description:
    'Sells plain-language risk readings of wallet requests (approvals, permits, transfers) to other agents over x402. ' +
    'Serves only agents that carry a valid Concordium badge.',
  skills: [
    { id: 'tx-risk-reading', name: 'Transaction risk reading', description: 'Decodes a wallet request and returns its risk with reasons. Paid per call over x402.', tags: ['risk', 'x402', 'security'] },
  ],
};

async function waitServed(url: string, hash: string) {
  for (let i = 0; i < 60; i++) {
    try {
      const res = await fetch(url, { cache: 'no-store' });
      if (res.ok && sha256Hex(new Uint8Array(await res.arrayBuffer())) === hash) return;
    } catch {}
    if (i === 0) console.log(`   waiting until ${url} serves the new card...`);
    await new Promise((r) => setTimeout(r, 10_000));
  }
  throw new Error(`${url} does not serve the expected bytes`);
}

async function registerOne(spec: AgentSpec, owner: LoadedAccount, wallet: LoadedAccount) {
  const state = loadState();
  const s = (state[spec.file] ??= { file: spec.file, txs: {} });
  const url = cardUrl(base!, spec.file);
  console.log(`\n== ${spec.name} (${url})`);

  if (!s.tokenId) {
    const card = await buildCard(spec, owner.address.address, url, wallet.address.address);
    const hash = writeCard(spec.file, card);
    publishCards(`agents: ${spec.name} card`);
    await waitServed(url, hash);
    s.txs.register = await register(owner, url, hash);
    console.log('   registered:', explorerTx(s.txs.register));
    s.tokenId = await findTokenId(owner.address.address, url);
    if (!s.tokenId) throw new Error('registered, but the token id was not found yet; run again in a minute');
    s.owner = owner.address.address;
    saveState(state);
  }

  if (!s.badge) {
    s.badge = await tokenAddress(s.tokenId);
    const card = await addBadge(
      (await buildCard(spec, owner.address.address, url, wallet.address.address, s.tokenId)),
      owner.address.address, s.tokenId, wallet.address.address,
    );
    s.cardSha256 = writeCard(spec.file, card);
    publishCards(`agents: ${spec.name} card with its Concordium badge`);
    await waitServed(url, s.cardSha256);
    s.txs.setAgentUri = await setAgentUri(owner, s.tokenId, url, s.cardSha256);
    console.log('   badge added:', s.badge, explorerTx(s.txs.setAgentUri));
    saveState(state);
  }

  if (s.agentWallet !== wallet.address.address) {
    s.txs.setAgentWallet = await setAgentWallet(owner, wallet, s.tokenId!);
    s.agentWallet = wallet.address.address;
    console.log('   agent wallet set:', explorerTx(s.txs.setAgentWallet));
    saveState(state);
  }

  console.log('   check_badge:', JSON.stringify(await checkBadge(s.badge!)).slice(0, 400));
}

const which = process.argv[2];
if (!which || which === 'guardian') await registerOne(GUARDIAN, loadAccount('owner'), loadAccount('agent'));
if (!which || which === 'oracle') await registerOne(ORACLE, loadAccount('oracle'), loadAccount('oracle'));
