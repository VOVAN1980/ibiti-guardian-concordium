// Owner proof: the human behind the Guardian agent proves "18 or older and not from a
// sanctioned country" with a zero-knowledge proof from the Concordium Browser Wallet.
// Nothing personal is revealed or stored; the verifier only confirms the statements.
import { createHash, randomBytes } from 'node:crypto';
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import path from 'node:path';
import { AccountAddress, Web3StatementBuilder } from '@concordium/web-sdk';
import { DATA_DIR } from './config.js';
import { grpc, rpcRetry } from './chain.js';

const VERIFIER = 'https://web3id-verifier.testnet.concordium.com/v0/verify';
const PROOF_FILE = path.join(DATA_DIR, 'owner-proof.json');
/** ISO 3166-1 alpha-2 codes on common sanctions lists. */
const SANCTIONED = ['KP', 'IR', 'SY', 'CU', 'BY', 'RU'];

export interface OwnerProof {
  verified: boolean;
  owner: string;
  badge: string;
  statements: string[];
  challenge: string;
  credentialId?: string;
  verifiedAt?: string;
  detail?: unknown;
  /** Where the proof is pinned in the agent registry (metadata key on the Guardian token). */
  onChain?: { key: string; value: string; sha256: string; recordUrl: string; tx: string; txUrl: string };
}

/** Open challenges and the exact statements each one asked for (single use, 10 minutes). */
const pending = new Map<string, { owner: string; badge: string; at: number; atomic: string }>();
const CHALLENGE_TTL = 10 * 60_000;

/** The atomic statements of one credential, in a canonical form for comparison. */
function canonical(statement: unknown): string {
  const list = Array.isArray(statement) ? statement : [];
  return JSON.stringify(
    list
      .map((s: any) => ({
        type: String(s?.type ?? ''),
        attributeTag: String(s?.attributeTag ?? ''),
        lower: s?.lower === undefined ? null : String(s.lower),
        upper: s?.upper === undefined ? null : String(s.upper),
        set: Array.isArray(s?.set) ? s.set.map(String).sort() : null,
      }))
      .sort((a, b) => `${a.type}|${a.attributeTag}`.localeCompare(`${b.type}|${b.attributeTag}`)),
  );
}

export function currentProof(): OwnerProof | null {
  return existsSync(PROOF_FILE) ? JSON.parse(readFileSync(PROOF_FILE, 'utf8')) : null;
}

/** Remembers the on-chain pin of the current proof. */
export function saveOnChain(onChain: NonNullable<OwnerProof['onChain']>) {
  const proof = currentProof();
  if (!proof) throw new Error('no owner proof to pin');
  writeFileSync(PROOF_FILE, JSON.stringify({ ...proof, onChain }, null, 2) + '\n');
}

async function identityProviderIndices(): Promise<number[]> {
  return rpcRetry(async () => {
    const out: number[] = [];
    for await (const ip of grpc.getIdentityProviders() as any) out.push(Number(ip.ipIdentity));
    return out;
  });
}

/** Credential ids of an account, so a proof can be tied to the owner's own account. */
async function accountCredentialIds(address: string): Promise<string[]> {
  const info: any = await rpcRetry(() => grpc.getAccountInfo(AccountAddress.fromBase58(address)));
  return Object.values(info.accountCredentials ?? {}).map((c: any) => String(c?.value?.contents?.credId ?? '').toLowerCase());
}

/** Builds a fresh challenge bound to the badge, the owner and the latest block. */
export async function newRequest(owner: string, badge: string) {
  const consensus: any = await rpcRetry(() => grpc.getConsensusStatus());
  const nonce = randomBytes(16).toString('hex');
  const challenge = createHash('sha256')
    .update(`${badge}|${owner}|${consensus.lastFinalizedBlock?.toString?.() ?? ''}|${nonce}`)
    .digest('hex');
  const ips = await identityProviderIndices();
  const built = new Web3StatementBuilder()
    .addForIdentityCredentials(ips, (b: any) => b.addMinimumAge(18).addNonMembership('nationality', SANCTIONED))
    .getStatements();
  const statements = JSON.parse(JSON.stringify(built, (_k, v) => (typeof v === 'bigint' ? v.toString() : v)));
  const now = Date.now();
  for (const [k, v] of pending) if (now - v.at > CHALLENGE_TTL) pending.delete(k);
  if (pending.size >= 50) pending.delete(pending.keys().next().value as string);
  pending.set(challenge, { owner, badge, at: now, atomic: canonical(statements?.[0]?.statement) });
  return { challenge, statements };
}

/** Sends the wallet's presentation to Concordium's verifier and records the outcome. */
export async function verifyPresentation(challenge: string, presentation: unknown): Promise<OwnerProof> {
  const req = pending.get(challenge);
  if (!req || Date.now() - req.at > CHALLENGE_TTL) throw new Error('unknown or expired challenge');
  pending.delete(challenge);
  const body = typeof presentation === 'string' ? presentation : JSON.stringify(presentation);
  const res = await fetch(VERIFIER, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body });
  const detail = await res.json().catch(() => ({}));
  // Everything below comes from the verifier's answer, not from what the browser sent:
  // - our exact challenge;
  // - exactly one credential, proving exactly the statements we asked for (18+, not sanctioned);
  // - that credential is one of the owner account's own credentials (did:ccd:<net>:cred:<credId>).
  const verifiedChallenge = (detail as any)?.challenge;
  const proven: any[] = Array.isArray((detail as any)?.credentialStatements) ? (detail as any).credentialStatements : [];
  const sameStatements = proven.length === 1 && canonical(proven[0]?.statement) === req.atomic;
  const credentialId: string | undefined = proven[0]?.id ? String(proven[0].id) : undefined;
  const credId = credentialId?.split(':').pop()?.toLowerCase() ?? '';
  const ownCreds = res.ok ? await accountCredentialIds(req.owner).catch(() => [] as string[]) : [];
  const proof: OwnerProof = {
    verified:
      res.ok &&
      verifiedChallenge === challenge &&
      sameStatements &&
      credId.length > 0 &&
      ownCreds.includes(credId),
    owner: req.owner,
    badge: req.badge,
    statements: ['age >= 18', 'nationality not in a sanctions list'],
    challenge,
    credentialId,
    verifiedAt: new Date().toISOString(),
    detail,
  };
  // A failed attempt never replaces a verified proof.
  if (proof.verified) {
    mkdirSync(DATA_DIR, { recursive: true });
    writeFileSync(PROOF_FILE, JSON.stringify(proof, null, 2) + '\n');
  }
  return proof;
}

/** The small page the owner opens on the PC; the Browser Wallet asks for consent. */
export const PROVE_PAGE = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Guardian owner proof</title>
<style>body{font:16px system-ui;max-width:560px;margin:48px auto;padding:0 16px;color:#111}button{font-size:16px;padding:10px 18px}
pre{white-space:pre-wrap;background:#f4f4f4;padding:12px;border-radius:8px}</style></head><body>
<h2>Prove you stand behind your Guardian agent</h2>
<p>Your Concordium wallet will prove two facts with a zero-knowledge proof: you are 18 or older, and your nationality
is not on a sanctions list. Nothing else about you is shared.</p>
<button id="go">Prove with Concordium Wallet</button><pre id="out"></pre>
<script>
const out = (t) => document.getElementById('out').textContent = t;
document.getElementById('go').onclick = async () => {
  try {
    const provider = window.concordium;
    if (!provider) return out('Concordium Wallet for Web is not installed in this browser.');
    await provider.connect();
    const req = await (await fetch('/owner/request', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' })).json();
    out('Waiting for your approval in the wallet...');
    const presentation = await provider.requestVerifiablePresentation(req.challenge, req.statements);
    const res = await fetch('/owner/verify', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ challenge: req.challenge, presentation: presentation.toString ? presentation.toString() : JSON.stringify(presentation) }) });
    const proof = await res.json();
    out(proof.verified ? 'Verified. Your Guardian agent now carries your owner proof.' : 'Not verified: ' + JSON.stringify(proof.detail || proof.error));
  } catch (e) { out('Error: ' + (e && e.message || e)); }
};
</script></body></html>`;
